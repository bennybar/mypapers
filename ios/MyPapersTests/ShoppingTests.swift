import Foundation
import SwiftData
import Testing
import UIKit
@testable import MyPapers

@MainActor
struct ShoppingTests {
    let answer = Data(#"""
    {"title":"שבת","date":"2026-12-18","items":[
    {"name":"עגבניות","quantity":"1 ק״ג","area":"produce","question":null,"choices":[]},
    {"name":"Milk","quantity":"","area":"dairy","question":null,"choices":[]},
    {"name":"חלב","quantity":"2","area":"dairy","question":"חלב או חלה?","cells":"p1 C7-D8","choices":[{"name":"חלה","area":"bakery"},{"name":"חלב","area":"dairy"}]},
    {"name":"","quantity":"","area":"other","question":"Last line?","choices":[]},
    {"name":" ","quantity":"","area":"other","question":null,"choices":[]}]}
    """#.utf8)

    func store() throws -> ShoppingStore {
        ShoppingStore(context: ModelContext(try ModelContainer(for: ShoppingList.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))))
    }

    func photo() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data([1]).write(to: url)
        return url
    }

    @Test func readsItemsAndQuestions() throws {
        let r = try ShoppingReading(json: answer)
        #expect(r.title == "שבת" && r.date == "2026-12-18")
        #expect(r.items.map(\.name) == ["עגבניות", "Milk", "חלב", "?"])
        #expect(r.items[2].choices.map(\.name) == ["חלב", "חלה"])
        #expect(r.items[2].spot == "p1 C7-D8" && r.items[3].spot == nil)
        #expect(r.items[0].question == nil && r.items[3].question == "Last line?")
        #expect(throws: (any Error).self) { try ShoppingReading(json: Data("{}".utf8)) }
    }

    /** Unclear items are asked about before there's a list; the answers (with their areas) make it. */
    @Test func asksThenMakesTheList() throws {
        let s = try store()
        let l = try s.add(photo: try photo())
        #expect(l.state == .reading && l.date == Day.today.iso)
        let r = try ShoppingReading(json: answer)
        s.finishReading(l.id, r)
        #expect(l.state == .asking && l.date == "2026-12-18")
        #expect(s.dirty().isEmpty)  // not synced until it's a list
        #expect(PaperFiles.exists(l.id))

        let typed = s.answer(l.id, [r.items[2].id: .choice(ShopChoice(name: "חלה", area: .bakery)), r.items[3].id: .typed("Basil")])
        #expect(typed == [r.items[3].id])
        #expect(l.state == .ready && l.items.allSatisfy { $0.question == nil })
        #expect(ShoppingList.areas(l.items).map(\.area) == [.produce, .bakery, .dairy, .other])
        #expect(l.items[2].name == "חלה" && l.items[2].quantity == "2")
        #expect(s.dirty().count == 1)
        // The photo stays until the list goes.
        #expect(l.photos == [l.id])
        s.delete(l.id)
        #expect(!PaperFiles.exists(l.id))
    }

    /** Anything the AI isn't sure of is asked: an unclear amount too, and an item it doubts without saying why. */
    @Test func asksAboutAmountsAndDoubts() throws {
        let s = try store()
        let l = try s.add(photo: try photo())
        let json = Data(#"""
        {"title":null,"date":null,"items":[
        {"name":"Milk","quantity":"1","area":"dairy","sure":55,"question":"1 or 7?","choices":[{"name":"Milk","quantity":"1","area":"dairy"},{"name":"Milk","quantity":"7","area":"dairy","sure":40}]},
        {"name":"חסה","quantity":"","area":"produce","sure":70,"question":null,"choices":[]},
        {"name":"Bread","quantity":"","area":"bakery","sure":98,"question":null,"choices":[]}]}
        """#.utf8)
        let r = try ShoppingReading(json: json)
        #expect(r.items.map(\.question) == ["1 or 7?", "זה נכון?", nil])
        #expect(r.items.map(\.sure) == [55, 70, 98] && r.items[0].choices.map(\.sure) == [55, 40])
        // "Ask about anything" off: only what the AI itself asks; the doubt still shows.
        let quiet = try ShoppingReading(json: json, askAnything: false)
        #expect(quiet.items.map(\.question) == ["1 or 7?", nil, nil] && quiet.items[1].sure == 70)
        #expect(ShoppingPrompts.read(today: .today, locale: Format.locale).contains("anything at all"))
        #expect(!ShoppingPrompts.read(today: .today, locale: Format.locale, askAnything: false).contains("anything at all"))
        #expect(r.items[0].choices.map(\.quantity) == ["1", "7"])
        #expect(r.items[1].choices.map(\.name) == ["חסה"])
        s.finishReading(l.id, r)
        s.answer(l.id, [r.items[0].id: .choice(r.items[0].choices[1]), r.items[1].id: .choice(r.items[1].choices[0])])
        #expect(l.items.map(\.name) == ["Milk", "חסה", "Bread"] && l.items[0].quantity == "7")
        #expect(l.items.map(\.sure) == [nil, nil, 98])  // confirmed ones have no doubt left
        s.delete(l.id)
    }

    @Test func leftOutItemGoes() throws {
        let s = try store()
        let l = try s.add(photo: try photo())
        let r = try ShoppingReading(json: answer)
        s.finishReading(l.id, r)
        s.answer(l.id, [r.items[3].id: .leaveOut])
        #expect(l.items.map(\.name) == ["עגבניות", "Milk", "חלב"])
    }

    @Test func tickedItemsLeaveTheirArea() throws {
        let s = try store()
        let l = ShoppingList()
        l.items = [ShopItem(name: "Milk", area: .dairy), ShopItem(name: "Bread", area: .bakery)]
        l.state = .ready
        s.context.insert(l)
        s.change(l.id, l.items[0].id) { $0.done = true }
        #expect(ShoppingList.areas(l.items).map(\.area) == [.bakery])
        #expect(!l.allDone)
        s.change(l.id, l.items[1].id) { $0.done = true }
        #expect(l.allDone)
    }

    /** A photo added to an open list: what's there already isn't added twice, unless that's turned off. */
    @Test func appendsWithoutDuplicates() throws {
        for skip in [true, false] {
            let s = try store()
            var appended: [Int] = []
            s.onAppended = { _, _, added, duplicates in appended = [added, duplicates] }
            let l = ShoppingList()
            l.items = [ShopItem(name: "Milk", quantity: "1", area: .dairy), ShopItem(name: "ביצים", area: .dairy, done: true), ShopItem(name: "Bread", area: .bakery)]
            l.state = .ready
            s.context.insert(l)
            let p = try s.add(photo: try photo(), appendTo: l.id, skipDuplicates: skip)
            #expect(s.all().map(\.id) == [l.id] && s.additions(l.id).map(\.id) == [p.id])
            let from = p.id
            let r = try ShoppingReading(json: Data(#"""
            {"title":null,"date":null,"items":[
            {"name":"milk ","quantity":"2","area":"dairy","question":null,"choices":[],"sameAs":null},
            {"name":"Eggs","quantity":"12","area":"dairy","question":null,"choices":[],"sameAs":2},
            {"name":"Rice","quantity":"","area":"pantry","question":"Rice or ice?","choices":[{"name":"Ice","area":"frozen"}],"sameAs":null}]}
            """#.utf8), existing: skip ? l.items : [])
            s.finishReading(p.id, r)
            #expect(p.state == .asking && l.items.count == 3)  // nothing added while there are questions
            s.answer(p.id, [r.items[2].id: .choice(ShopChoice(name: "Ice", area: .frozen))])
            #expect(l.photos == [from])
            #expect(s.live(from) == nil && s.additions(l.id).isEmpty)
            if skip {
                #expect(l.items.map(\.name) == ["Milk", "ביצים", "Bread", "Ice"])
                #expect(l.items.map(\.quantity) == ["1 + 2", "12", "", ""])
                #expect(l.items.allSatisfy { !$0.done })  // eggs are to buy again
                #expect(appended == [1, 2])
            } else {
                #expect(l.items.map(\.name) == ["Milk", "ביצים", "Bread", "milk", "Eggs", "Ice"])
                #expect(appended == [3, 0])
            }
            s.delete(l.id)
            #expect(!PaperFiles.exists(from))
        }
    }

    /** The list it was for is gone meanwhile: it becomes a list of its own. */
    @Test func appendToAGoneListMakesANewOne() throws {
        let s = try store()
        let p = try s.add(photo: try photo(), appendTo: "gone")
        s.finishReading(p.id, try ShoppingReading(json: Data(#"{"title":null,"date":null,"items":[{"name":"Milk","quantity":"","area":"dairy","question":null,"choices":[],"sameAs":null}]}"#.utf8)))
        #expect(s.all().map(\.id) == [p.id] && p.state == .ready && s.dirty().count == 1)
    }

    /** The cells the AI names are the piece shown: what's written there is on it. */
    @Test func cropsTheItemFromItsCells() throws {
        // 600 x 800: columns 100 wide, 24 rows 33.3 high. A black block across C7 and D7.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let page = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800), format: format).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            UIColor.black.setFill(); ctx.fill(CGRect(x: 210, y: 205, width: 180, height: 22))
        }.cgImage!
        let spot = try #require(AIInput.crop([page], cells: "p1 C7-D7"))
        #expect((260...275).contains(spot.width) && (65...70).contains(spot.height))
        #expect(AIInput.crop([page, page], cells: "p2 c7")?.width == AIInput.crop([page], cells: "C7")?.width)
        #expect(AIInput.crop([page], cells: "D7-C7")?.width == spot.width)
        // At the edge: cut to the page.
        #expect(AIInput.crop([page], cells: "A1") != nil && AIInput.crop([page], cells: "F24") != nil)
        for bad in ["", "p2 C7", "C25", "C0", "bottom right", "G3"] { #expect(AIInput.crop([page], cells: bad) == nil) }
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try UIImage(cgImage: AIInput.gridded(page)).pngData()?.write(to: URL(filePath: dir).appending(path: "grid.png"))
            try UIImage(cgImage: spot).pngData()?.write(to: URL(filePath: dir).appending(path: "spot.png"))
        }
    }

    @Test func countsStep() {
        func up(_ q: String) -> String? { ShopCount(q).map { var c = $0; c.count += 1; return c.text } }
        #expect(up("") == "2" && up("2") == "3" && up("1 + 2") == "4")
        #expect(up("1 ק״ג") == "2 ק״ג" && up("3 packs") == "4 packs" && up("500g") == "501g")
        for q in ["חצי קילו", "1.5 kg", "1/2", "2-3", "1 kg + 2", "a few"] { #expect(ShopCount(q) == nil) }
    }

    /** Strict structured output: valid JSON, every area allowed. */
    @Test func schemasAreValid() throws {
        for s in [ShoppingPrompts.readSchema, ShoppingPrompts.sortSchema] {
            #expect((try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])?["type"] as? String == "object")
            #expect(ShopArea.allCases.allSatisfy { s.contains("\"\($0.rawValue)\"") })
        }
    }

    @Test func listsSync() async throws {
        let drive = FakeDrive()
        let a = try Phone(drive), b = try Phone(drive)
        let l = ShoppingList(id: "s1", now: 1000)
        l.items = [ShopItem(name: "חלב", quantity: "2", area: .dairy)]
        l.state = .ready
        a.lists.context.insert(l)
        a.lists.save()
        // Still being read: stays on this phone.
        a.lists.context.insert(ShoppingList(id: "s2", now: 1000))
        a.lists.save()
        try await a.sync()
        #expect(await drive.names == ["s1.list"])
        let reads = await drive.reads
        try await a.sync()
        #expect(await drive.reads == reads)

        try await b.sync()
        let there = try #require(b.lists.live("s1"))
        #expect(there.items == l.items && there.state == .ready && there.date == l.date)
        #expect(b.store.all().isEmpty)

        b.lists.change("s1", there.items[0].id) { $0.done = true }
        try await b.sync(); try await a.sync()
        #expect(a.lists.live("s1")?.allDone == true)

        a.lists.delete("s1")
        try await a.sync(); try await b.sync()
        #expect(a.lists.get("s1") == nil && b.lists.get("s1") == nil)
        #expect(await drive.files.isEmpty)
    }
}
