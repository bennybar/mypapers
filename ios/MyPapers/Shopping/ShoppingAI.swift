import Foundation

/** What the AI read off a photo of a shopping list. */
struct ShoppingReading: Sendable {
    var title = ""
    var date: String?
    var items: [ShopItem] = []

    /** Less sure than this is asked about, with "Ask about anything" on. */
    static let sureEnough = 90

    /** [existing]: the list it's added to, as numbered in the prompt; [askAnything]: an item it isn't sure of is asked about even without a question. */
    init(json: Data, existing: [ShopItem] = [], askAnything: Bool = true) throws {
        guard let o = try JSONSerialization.jsonObject(with: json) as? [String: Any], let list = o["items"] as? [[String: Any]] else { throw AIError.badAnswer }
        func percent(_ v: Any?) -> Int? { (v as? NSNumber).map { min(100, max(0, $0.intValue)) } }
        func text(_ v: Any?) -> String { (v as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        title = text(o["title"])
        date = (o["date"] as? String).flatMap { Day(iso: $0)?.iso }
        items = list.compactMap { i in
            var seen = Set<String>()
            let choices = (i["choices"] as? [[String: Any]] ?? [])
                .map { ShopChoice(name: text($0["name"]), area: ShopArea(rawValue: text($0["area"])) ?? .other, quantity: text($0["quantity"]).nilIfEmpty ?? text(i["quantity"]), sure: percent($0["sure"])) }
                .filter { !$0.name.isEmpty && seen.insert("\($0.name)|\($0.quantity ?? "")".lowercased()).inserted }
            var question = text(i["question"])
            // Nothing readable at all is still asked about (the user can type it); without a question there's nothing to show.
            let name = text(i["name"]).nilIfEmpty ?? choices.first?.name ?? ""
            guard !name.isEmpty || !question.isEmpty else { return nil }
            // Not sure, but it didn't say of what: asked all the same.
            let sure = percent(i["sure"])
            if askAnything, question.isEmpty, let sure, sure < Self.sureEnough { question = isRtl(name) ? "זה נכון?" : "Is this right?" }
            var item = ShopItem(name: name.isEmpty ? "?" : name, quantity: text(i["quantity"]), area: ShopArea(rawValue: text(i["area"])) ?? .other)
            item.sure = sure
            if question.isEmpty {
                if let n = (i["sameAs"] as? NSNumber)?.intValue, existing.indices.contains(n - 1) { item.sameAs = existing[n - 1].id }
            } else {
                item.question = question
                item.spot = text(i["cells"]).nilIfEmpty
                // The best guess is always one of the choices, first.
                let best = ShopChoice(name: name, area: item.area, quantity: item.quantity, sure: sure)
                item.choices = (name.isEmpty ? [] : [best]) + choices.filter { $0.name.lowercased() != name.lowercased() || $0.quantity != best.quantity }
            }
            return item
        }
    }
}

enum ShoppingPrompts {
    private static let areas = """
    produce (fruit, vegetables, fresh herbs), bakery (bread, pitas, challah, cakes), deli (salads, hummus, olives, sliced cold cuts and pickles from the counter), meat (fresh meat, poultry, fish), dairy (milk, cheese, yogurt, eggs, butter), pantry (rice, pasta, flour, sugar, oil, spices, sauces, cans, cereal, coffee, tea), snacks (chips, cookies, chocolate, nuts), drinks (water, juice, soda, wine, beer), cleaning (detergents, dish soap, sponges, trash bags, toilet paper, paper towels), toiletries (shampoo, soap, toothpaste, razors), baby (diapers, wipes, formula), pets, home (kitchenware, batteries, light bulbs, disposables), frozen (anything frozen, ice cream), other (only if nothing fits)
    """

    /** [existing]: what's on the list this photo is added to, to find duplicates (empty: none to look for). */
    static func read(today: Day, locale: Locale, existing: [ShopItem] = [], askAnything: Bool = true) -> String {
        let ask = askAnything
            ? "null when sure is \(ShoppingReading.sureEnough) or more. Otherwise (the product, the quantity or unit, a brand or size, whether a line is crossed out, whether two words are one item or two: anything at all)"
            : "null, unless you can't tell which product is written (a word that could be two different products, or that can't be read). Not about brands, sizes or quantities, or when the rest of the list makes it clear. Then"
        return """
        The attached photo is a shopping list, usually handwritten, in Hebrew, English or both. Turn it into a list of items.
        The page may come whole and then in overlapping close-ups: read the words from the close-ups, use the whole page for the order, and list each item once.
        - title: a heading written on the list (e.g. "שבת"), or null. Never make one up; "shopping list" itself isn't a title.
        - date: a date written on the list as YYYY-MM-DD, or null. Numeric dates are \(Format.dayFirst(locale) ? "day before month" : "month before day"). Today is \(today.iso); with no year written, use the one that brings it closest to today.
        - items: one per thing to buy, in the order written, several on one line separately. Leave out items that are crossed out or ticked, and anything that isn't something to buy.
          - name: the product as written, in its own language and script (don't translate), spelling mistakes fixed, without the quantity.
          - quantity: the amount as written ("2", "חצי קילו", "3 packs"), or "".
          - area: where it is in a supermarket: \(areas).
          - sure: how sure you are that the name and the quantity are exactly what's written, 0 to 100. 100 only if every letter and number is plainly legible; under \(ShoppingReading.sureEnough) for anything you worked out from context, from a partly legible word, or by picking the likelier of two readings. Be honest: it's shown to the user.
          - question: \(ask), a short question for the user in the list's language (e.g. "חלב או חלה?", "Leeks or leaves?", "1 or 7?", "Is this crossed out?"). The user is shown that piece of the photo right above the question, so never say where on the page it is. Don't leave an unclear item out.\(askAnything ? " When in doubt, ask: one question too many is better than a wrong item." : "")
          - cells: with a question, or when sure is under \(ShoppingReading.sureEnough), where the item is written: the page and the first and last grid cell its words cross, read off the picture with the grid, e.g. "p1 C7-E8" (one cell: "p1 C7"). Only that item, tightly. Otherwise null.
          - choices: with a question, 2 to 4 things it may be, the likeliest first, each with its own quantity and area, and how likely it is (sure, 0 to 100); name and quantity are then the likeliest. Otherwise empty.
          - sameAs: \(existing.isEmpty ? "always null." : "the number of the item below that is the same product, also when it's in the other language, singular or plural, or spelled differently; null if none is. A different kind of product isn't the same (cherry tomatoes and tomatoes, milk and chocolate milk).\nAlready on the list:\n" + existing.enumerated().map { "\($0.offset + 1). \($0.element.name)" }.joined(separator: "\n"))
        """
    }

    static func sort(_ names: [String]) -> String {
        """
        These shopping list items (Hebrew or English) were typed by hand. Answer with one item for each, in the same order:
        - name: the product exactly as typed, in its own language, without the amount to buy.
        - quantity: the amount to buy as typed ("2 חלב" → "2", "flour 1 kg" → "1 kg", "חצי קילו עגבניות" → "חצי קילו"), or "". A number that belongs to the product (7UP, milk 3%, "Coke Zero 1.5L" as a bottle size) stays in the name.
        - area: where it is in a supermarket: \(areas).
        \(names.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        """
    }

    private static let areaEnum = #"{"type":"string","enum":["# + ShopArea.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",") + "]}"

    static let readSchema = #"""
    {"type":"object","additionalProperties":false,"required":["title","date","items"],
    "properties":{"title":{"type":["string","null"]},"date":{"type":["string","null"]},
    "items":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["name","quantity","area","sure","question","cells","choices","sameAs"],
    "properties":{"name":{"type":"string"},"quantity":{"type":"string"},"area":AREA,"sure":{"type":"integer"},"question":{"type":["string","null"]},"cells":{"type":["string","null"]},"sameAs":{"type":["integer","null"]},
    "choices":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["name","quantity","area","sure"],"properties":{"name":{"type":"string"},"quantity":{"type":"string"},"area":AREA,"sure":{"type":"integer"}}}}}}}}}
    """#.replacingOccurrences(of: "AREA", with: areaEnum)

    static let sortSchema = #"{"type":"object","additionalProperties":false,"required":["items"],"properties":{"items":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["name","quantity","area"],"properties":{"name":{"type":"string"},"quantity":{"type":"string"},"area":AREA}}}}}"#
        .replacingOccurrences(of: "AREA", with: areaEnum)
}

extension AIService {
    /** Reads a photo of a shopping list, close up (it's usually handwriting); [existing]: the items to find duplicates of. */
    func readShopping(photo: URL, existing: [ShopItem] = []) async throws -> ShoppingReading {
        // Settings → Shopping lists; on until turned off.
        let askAnything = UserDefaults.standard.object(forKey: "shopping.askAnything") as? Bool ?? true
        let config = try config()
        let input = try await Task.detached(priority: .userInitiated) {
            try AIInput.closeUpParts(fileURL: photo, mimeType: nil, fileName: nil) + AIInput.gridParts(fileURL: photo)
        }.value
        let json = try await client.completeLong(config, prompt: ShoppingPrompts.read(today: .today, locale: Format.locale, existing: existing, askAnything: askAnything), parts: input,
                                                 schemaName: "shopping_list", schema: ShoppingPrompts.readSchema, effort: "medium")
        return try ShoppingReading(json: Data(json.utf8), existing: existing, askAnything: askAnything)
    }

    /** Each typed item's product, amount and area. */
    func sortItems(_ names: [String]) async throws -> [ShopChoice] {
        let json = try await client.complete(try config(), prompt: ShoppingPrompts.sort(names), parts: [], schemaName: "sorted", schema: ShoppingPrompts.sortSchema)
        let o = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        guard let items = o?["items"] as? [[String: Any]], items.count == names.count else { throw AIError.badAnswer }
        func text(_ v: Any?) -> String { (v as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return items.map { ShopChoice(name: text($0["name"]), area: ShopArea(rawValue: text($0["area"])) ?? .other, quantity: text($0["quantity"])) }
    }
}

extension AIJobs {
    static func shoppingKey(_ id: String) -> String { "shopping-\(id)" }

    /** Makes the list from its photo; what the AI isn't sure of is asked before the list is made. */
    func readShopping(_ id: String, in lists: ShoppingStore) {
        lists.markReading(id)
        let l = lists.live(id)
        let target = l.flatMap(lists.target)
        let existing = l?.skipDuplicates == true ? target?.items ?? [] : []
        start(Self.shoppingKey(id), title: target == nil ? "Making your shopping list" : "Adding to your shopping list", subtitle: "Reading the photo") {
            do {
                let r = try await self.withRetries { try await self.service.readShopping(photo: PaperFiles.url(id), existing: existing) }
                if r.items.isEmpty { return lists.fail(id, "No shopping items found in this photo") }
                lists.finishReading(id, r)
                let questions = r.items.filter { $0.question != nil }.count
                if questions > 0 {
                    Self.notify("Your shopping list needs you", questions == 1 ? "1 item isn't clear" : "\(questions) items aren't clear", listId: id)
                } else {
                    // Added to another list: this one is gone.
                    Self.notify("Shopping list ready", r.items.count == 1 ? "1 item" : "\(r.items.count) items", listId: lists.live(id) == nil ? target?.id : id)
                }
            } catch {
                lists.fail(id, Self.cancelled(error) ? "Stopped" : error.localizedDescription)
            }
        }
    }

    /** Puts items whose name was typed in their area, the amount apart from the name (left under Other if the AI can't be asked now). The task says if it went well; nil: nothing to ask. */
    @discardableResult
    func sortShopping(_ id: String, items: [String], in lists: ShoppingStore) -> Task<Bool, Never>? {
        let named = (lists.live(id)?.items ?? []).filter { items.contains($0.id) }
        guard !named.isEmpty, service.settings.config.isSet else { return nil }
        return Task {
            guard let sorted = try? await service.sortItems(named.map(\.name)) else { return false }
            let skipDuplicates = UserDefaults.standard.object(forKey: "shopping.skipDuplicates") as? Bool ?? true
            for (item, s) in zip(named, sorted) { lists.sorted(id, item, as: s, skipDuplicates: skipDuplicates) }
            return true
        }
    }
}
