import Foundation
import Observation
import SwiftData

/** The supermarket's areas, in the order you walk through them. The raw value is what's synced and what the AI answers with. */
enum ShopArea: String, CaseIterable, Codable, Sendable {
    case produce, bakery, deli, meat, dairy, pantry, snacks, drinks, cleaning, toiletries, baby, pets, home, frozen, other

    func name(hebrew: Bool) -> String {
        switch self {
        case .produce: hebrew ? "פירות וירקות" : "Fruit & Vegetables"
        case .bakery: hebrew ? "לחם ומאפים" : "Bakery"
        case .deli: hebrew ? "מעדנייה" : "Deli"
        case .meat: hebrew ? "בשר, עוף ודגים" : "Meat & Fish"
        case .dairy: hebrew ? "מוצרי חלב וביצים" : "Dairy & Eggs"
        case .pantry: hebrew ? "מזווה ושימורים" : "Pantry"
        case .snacks: hebrew ? "חטיפים ומתוקים" : "Snacks & Sweets"
        case .drinks: hebrew ? "משקאות" : "Drinks"
        case .cleaning: hebrew ? "ניקיון" : "Cleaning"
        case .toiletries: hebrew ? "טיפוח והיגיינה" : "Toiletries"
        case .baby: hebrew ? "תינוקות" : "Baby"
        case .pets: hebrew ? "חיות מחמד" : "Pets"
        case .home: hebrew ? "לבית" : "Home"
        case .frozen: hebrew ? "קפואים" : "Frozen"
        case .other: hebrew ? "אחר" : "Other"
        }
    }
}

/** One thing an unclear item may be; [quantity] nil: as on the item. */
struct ShopChoice: Codable, Hashable, Sendable {
    var name: String
    var area: ShopArea
    var quantity: String?
    /** How likely the AI says this one is, in percent. */
    var sure: Int?
}

struct ShopItem: Codable, Hashable, Identifiable, Sendable {
    var id = UUID().uuidString.lowercased()
    var name: String
    /** As written ("2", "חצי קילו"); "" = none. */
    var quantity = ""
    var area: ShopArea = .other
    var done = false
    /** What the AI asks when it isn't sure what's written; nil = sure, or answered. */
    var question: String?
    /** Where it's written on the photo, as grid cells ([AIInput.crop]). */
    var spot: String?
    /** What it may be, the likeliest first. */
    var choices: [ShopChoice] = []
    /** Read from a photo added to a list: the id of the item there that the AI says is the same product. */
    var sameAs: String?
    /** How sure the AI is of what it read, in percent; nil = typed, or confirmed by the user. */
    var sure: Int?
}

/** A quantity's count, to step up and down: "2", "2 packs" (2, the rest kept), "1 + 2" (3), "" (1). nil for one without a number ("חצי קילו"). */
struct ShopCount: Equatable {
    var count: Int
    var rest: String

    init?(_ quantity: String) {
        let q = quantity.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = q.split(separator: "+").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        if q.isEmpty { count = 1; rest = "" }
        else if !parts.isEmpty, parts.allSatisfy({ $0 != nil }) { count = parts.reduce(0) { $0 + $1! }; rest = "" }
        else {
            // A whole number, then something else: not 1.5, 1/2 or 2-3.
            let digits = q.prefix { ("0"..."9").contains($0) }
            let after = q.dropFirst(digits.count)
            guard let n = Int(digits), let next = after.first, next.isWhitespace || next.isLetter, !after.contains("+") else { return nil }
            count = n
            rest = String(after)
        }
    }

    var text: String { "\(count)\(rest)" }
}

enum ShopState: String { case reading, asking, ready, failed }

/**
 * A shopping list made from a photo. Synced as `<id>.list` in the app's Drive folder once it's ready
 * (the photos and the AI's questions stay on this phone).
 */
@Model
final class ShoppingList {
    @Attribute(.unique) var id: String
    /** Written on the paper ("Shabbat"); "" = none. */
    var title: String = ""
    /** ISO date: written on the paper, else the day it was photographed. */
    var date: String
    var itemsData: Data = Data()
    var stateName: String = ShopState.reading.rawValue
    var error: String?
    /** A photo being added to that list: its items go there once they're clear, and this row goes. */
    var appendTo: String?
    /** With [appendTo]: what's already on the list isn't added again. */
    var skipDuplicates: Bool = true
    /** The photos added to this list later (its first one is under its own id); all in [PaperFiles]. */
    var addedPhotos: [String] = []
    var createdAt: Int64
    var updatedAt: Int64
    /** The Drive id of its file; nil = never pushed. */
    var rev: String?
    var dirty: Bool = true
    var deleted: Bool = false

    init(id: String = UUID().uuidString.lowercased(), date: String = Day.today.iso, now: Int64 = Clock.nowMs) {
        self.id = id
        self.date = date
        createdAt = now
        updatedAt = now
    }

    var items: [ShopItem] {
        get { (try? JSONDecoder().decode([ShopItem].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var state: ShopState {
        get { ShopState(rawValue: stateName) ?? .ready }
        set { stateName = newValue.rawValue }
    }

    /** Its original photos that are on this phone. */
    var photos: [String] { ([id] + addedPhotos).filter(PaperFiles.exists) }

    var hebrew: Bool { isRtl(title + items.map(\.name).joined()) }
    var displayTitle: String { !title.isEmpty ? title : hebrew ? "רשימת קניות" : "Shopping list" }
    var allDone: Bool { state == .ready && !items.isEmpty && items.allSatisfy(\.done) }

    /**
     * [new] added to [items]; with [skipDuplicates], one already there (the same name, or the same product
     * says the AI) isn't added again: its quantity is added to the one there, and if that was ticked it's
     * to buy again. Returns the items and how many were duplicates.
     */
    static func appending(_ new: [ShopItem], to items: [ShopItem], skipDuplicates: Bool) -> (items: [ShopItem], duplicates: Int) {
        func key(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var out = items, duplicates = 0
        for var n in new {
            let same = n.sameAs
            n.sameAs = nil
            guard skipDuplicates, let i = out.firstIndex(where: { $0.id == same }) ?? out.firstIndex(where: { key($0.name) == key(n.name) }) else {
                out.append(n)
                continue
            }
            duplicates += 1
            let old = out[i].quantity
            if out[i].done || old.isEmpty { out[i].quantity = n.quantity.isEmpty ? old : n.quantity }
            else if !n.quantity.isEmpty, key(old) != key(n.quantity) { out[i].quantity = "\(old) + \(n.quantity)" }
            out[i].done = false
        }
        return (out, duplicates)
    }

    /** What's left to buy, by area in the store's order; areas with nothing left aren't there. */
    static func areas(_ items: [ShopItem]) -> [(area: ShopArea, items: [ShopItem])] {
        ShopArea.allCases.compactMap { a in
            let here = items.filter { $0.area == a && !$0.done }
            return here.isEmpty ? nil : (a, here)
        }
    }
}

/** A list as its Drive file. */
enum ShoppingJSON {
    private struct File: Codable {
        struct Item: Codable { var id: String; var name: String; var quantity: String; var area: String; var done: Bool; var sure: Int? }
        var id: String
        var type = "shopping"
        var title: String
        var date: String
        var items: [Item]
        var createdAt: Int64
        var updatedAt: Int64
    }

    static func encode(_ l: ShoppingList) throws -> Data {
        try JSONEncoder().encode(File(
            id: l.id, title: l.title, date: l.date,
            items: l.items.map { .init(id: $0.id, name: $0.name, quantity: $0.quantity, area: $0.area.rawValue, done: $0.done, sure: $0.sure) },
            createdAt: l.createdAt, updatedAt: l.updatedAt))
    }

    static func apply(_ data: Data, to l: ShoppingList) throws {
        let f = try JSONDecoder().decode(File.self, from: data)
        l.title = f.title
        l.date = f.date
        l.items = f.items.map { ShopItem(id: $0.id, name: $0.name, quantity: $0.quantity, area: ShopArea(rawValue: $0.area) ?? .other, done: $0.done, sure: $0.sure) }
        l.createdAt = f.createdAt
        l.updatedAt = f.updatedAt
        l.state = .ready
        l.error = nil
    }

    static func updatedAt(_ data: Data) -> Int64 { (try? JSONDecoder().decode(File.self, from: data))?.updatedAt ?? 0 }
}

/** Every change to the shopping lists goes through here, as [PaperStore] does for papers. */
@MainActor @Observable
final class ShoppingStore {
    @ObservationIgnored let context: ModelContext
    /** After every local change: schedules a sync. */
    @ObservationIgnored var onChanged: () -> Void = {}
    /** A photo's items went into an open list: the photo's row, the list, how many were added and how many were there already. */
    @ObservationIgnored var onAppended: (_ from: String, _ to: String, _ added: Int, _ duplicates: Int) -> Void = { _, _, _, _ in }
    private(set) var version = 0

    init(context: ModelContext) { self.context = context }

    func rows() -> [ShoppingList] { (try? context.fetch(FetchDescriptor<ShoppingList>())) ?? [] }
    /** The newest first (photos being added to a list aren't lists of their own). */
    func all() -> [ShoppingList] { rows().filter { !$0.deleted && target($0) == nil }.sorted { $0.createdAt > $1.createdAt } }
    /** The photos being added to list [id]. */
    func additions(_ id: String) -> [ShoppingList] { rows().filter { !$0.deleted && $0.appendTo == id }.sorted { $0.createdAt < $1.createdAt } }
    /** The list [l]'s items go to; nil = it's a list of its own (or that list is gone meanwhile). */
    func target(_ l: ShoppingList) -> ShoppingList? { l.appendTo.flatMap(live) }
    func get(_ id: String) -> ShoppingList? { rows().first { $0.id == id } }
    func live(_ id: String) -> ShoppingList? { get(id).flatMap { $0.deleted ? nil : $0 } }
    /** To push: only finished lists, and deletions. */
    func dirty() -> [ShoppingList] { rows().filter { $0.dirty && ($0.deleted || $0.state == .ready) } }

    func save() {
        try? context.save()
        version += 1
    }

    func update(_ l: ShoppingList) {
        l.updatedAt = Clock.nowMs
        l.dirty = true
        save()
        onChanged()
    }

    func remove(_ l: ShoppingList) {
        l.photos.forEach(PaperFiles.delete)
        context.delete(l)
        save()
    }

    /** A new list to be read from [photo] (an image or a scanned PDF), copied in; [appendTo]: for that list instead. */
    func add(photo: URL, appendTo: String? = nil, skipDuplicates: Bool = true) throws -> ShoppingList {
        let l = ShoppingList()
        l.appendTo = appendTo
        l.skipDuplicates = skipDuplicates
        try FileManager.default.copyItem(at: photo, to: PaperFiles.url(l.id))
        context.insert(l)
        save()
        return l
    }

    func change(_ id: String, _ item: String, _ edit: (inout ShopItem) -> Void) {
        guard let l = live(id), let i = l.items.firstIndex(where: { $0.id == item }) else { return }
        var items = l.items
        edit(&items[i])
        l.items = items
        update(l)
    }

    /** An empty list, to type items into. */
    func addEmpty() -> ShoppingList {
        let l = ShoppingList()
        l.state = .ready
        context.insert(l)
        update(l)
        return l
    }

    /** What the AI made of [item] as it was typed: its area, and its amount apart from its name ("2 milk"). With [skipDuplicates], a name that is then on the list already joins that one. */
    func sorted(_ id: String, _ item: ShopItem, as s: ShopChoice, skipDuplicates: Bool) {
        // Renamed again meanwhile: that change sorts it.
        guard let l = live(id), let i = l.items.firstIndex(where: { $0.id == item.id }), l.items[i].name == item.name else { return }
        var items = l.items, new = items[i]
        // Put in an area by hand meanwhile: it stays there.
        if new.area == item.area { new.area = s.area }
        if new.quantity.isEmpty, let q = s.quantity?.nilIfEmpty, !s.name.isEmpty {
            new.name = s.name
            new.quantity = q
            let others = items.filter { $0.id != new.id }
            let (joined, duplicates) = ShoppingList.appending([new], to: others, skipDuplicates: skipDuplicates)
            if duplicates > 0 { items = joined } else { items[i] = new }
        } else { items[i] = new }
        l.items = items
        update(l)
    }

    /** An item typed by hand, under Other until it's sorted. Returns its id; nil if it was there already (and then is to buy again). */
    func addItem(_ id: String, _ name: String, skipDuplicates: Bool) -> String? {
        guard let l = live(id) else { return nil }
        let new = ShopItem(name: name, area: .other)
        let (items, duplicates) = ShoppingList.appending([new], to: l.items, skipDuplicates: skipDuplicates)
        l.items = items
        update(l)
        return duplicates == 0 ? new.id : nil
    }

    func removeItem(_ id: String, _ item: String) {
        guard let l = live(id) else { return }
        l.items = l.items.filter { $0.id != item }
        update(l)
    }

    /** What the AI read: straight to a list, or questions first. */
    func finishReading(_ id: String, _ r: ShoppingReading) {
        guard let l = live(id) else { return }
        l.title = r.title
        if let d = r.date { l.date = d }
        l.items = r.items
        l.error = nil
        l.state = r.items.contains { $0.question != nil } ? .asking : .ready
        if l.state == .ready { settle(l) } else { update(l) }
    }

    func fail(_ id: String, _ message: String) {
        guard let l = live(id) else { return }
        l.state = .failed
        l.error = message
        save()
    }

    func markReading(_ id: String) {
        guard let l = live(id) else { return }
        l.state = .reading
        l.error = nil
        save()
    }

    /** The user's answers by item (nil = not on the list); an item without one keeps the AI's best guess. Returns the typed ones, whose area isn't known. */
    @discardableResult
    func answer(_ id: String, _ answers: [String: ShopAnswer]) -> [String] {
        guard let l = live(id), l.state == .asking else { return [] }
        var typed: [String] = []
        l.items = l.items.compactMap { item in
            guard item.question != nil else { return item }
            var i = item
            i.question = nil
            i.spot = nil
            if answers[item.id] != nil { i.sure = nil }
            i.choices = []
            switch answers[item.id] {
            case .choice(let c): i.name = c.name; i.area = c.area; i.quantity = c.quantity ?? i.quantity
            case .typed(let s): i.name = s; i.area = .other; typed.append(i.id)
            case .leaveOut: return nil
            case nil: break
            }
            return i
        }
        l.state = .ready
        settle(l)
        return typed
    }

    /** Everything is clear: a list of its own, or its items added to the open one. */
    private func settle(_ l: ShoppingList) {
        guard let to = target(l) else {
            l.appendTo = nil
            return update(l)
        }
        let (items, duplicates) = ShoppingList.appending(l.items, to: to.items, skipDuplicates: l.skipDuplicates)
        let from = l.id, added = l.items.count - duplicates
        to.items = items
        to.addedPhotos += [from] + l.addedPhotos
        context.delete(l)
        update(to)
        onAppended(from, to.id, added, duplicates)
    }

    func delete(_ id: String) {
        guard let l = live(id) else { return }
        l.deleted = true
        l.photos.forEach(PaperFiles.delete)
        update(l)
    }
}

/** An answer to "what is this item?". */
enum ShopAnswer: Hashable {
    case choice(ShopChoice)
    case typed(String)
    case leaveOut
}
