import XCTest

/** Taps through the main screens with made-up papers (-demo) and saves screenshots for review. */
final class ScreensUITests: XCTestCase {
    private func save(_ name: String) {
        let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] ?? NSTemporaryDirectory()
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    @MainActor
    func testSearchTab() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        app.tabBars.buttons["Search"].firstMatch.tap()
        sleep(1)
        save("ui-search-empty")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no search field in the Search tab")
        field.tap()
        field.typeText("bill")
        sleep(1)
        save("ui-search-typed")
    }

    @MainActor
    func testPapersScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-style", "cards"]
        app.launch()
        sleep(1)
        save("ui-papers")
        app.buttons["Filter"].firstMatch.tap()
        sleep(1)
        save("ui-filter-menu")
        app.tap()
        app.cells.containing(.staticText, identifier: "Washing machine warranty").firstMatch.tap()
        sleep(2)
        save("ui-paper")
        app.swipeUp()
        sleep(1)
        save("ui-paper-scrolled")
        XCTAssertTrue(app.navigationBars["Washing machine warranty"].waitForExistence(timeout: 3), "tapping a paper didn't open it")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Gmail"].firstMatch.tap()
        sleep(1)
        save("ui-gmail")
        app.buttons["Settings"].firstMatch.tap()
        sleep(1)
        save("ui-settings")
    }

    @MainActor
    func testTapOpensPaper() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-style", "cards"]
        app.launch()
        let row = app.cells.containing(.staticText, identifier: "Washing machine warranty").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        save("ui-tap")
        XCTAssertTrue(app.navigationBars["Washing machine warranty"].exists, "tapping a paper didn't open it")
    }

    @MainActor
    func testFileOpensFullScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-open", "paper"]
        app.launch()
        let page = app.buttons["Open the file full screen"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        page.tap()
        sleep(6)
        save("ui-quicklook")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5) || app.navigationBars.count > 1, "the file didn't open")
    }

    /** An unclear item is answered and the list is made; ticking moves to Done, and the last tick removes the list. */
    @MainActor
    func testShopping() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-open", "shoppingAsk"]
        app.launch()
        // One at a time: an answer brings the next, and one can go back.
        let first = app.staticTexts["1 או 7 ק״ג?"].firstMatch, second = app.staticTexts["חלב או חלה?"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists, "both questions at once")
        sleep(1)
        save("ui-shopping-ask")
        let kilo = app.buttons.matching(NSPredicate(format: "label CONTAINS '1 ק״ג'")).firstMatch
        kilo.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5), "the next question didn't come")
        app.buttons["הקודם"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(kilo.isSelected, "the answer was lost going back")
        sleep(1)
        save("ui-shopping-ask-back")
        kilo.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        sleep(1)
        save("ui-shopping-ask-2")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'חלה'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["לחם ומאפים"].waitForExistence(timeout: 5), "the answer isn't in its area")
        save("ui-shopping-made")
        app.buttons["Original photo"].firstMatch.tap()
        sleep(4)
        save("ui-shopping-photo")
        XCTAssertFalse(app.buttons["Add to list"].firstMatch.isHittable, "the photo didn't open")
        app.terminate()

        // An item edited: new quantity and area.
        app.launchArguments = ["-demo", "-open", "shopping"]
        app.launch()
        XCTAssertTrue(app.staticTexts["ליל שישי"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["ליל שישי"].firstMatch.tap()
        let challah = app.buttons["חלה"].firstMatch
        XCTAssertTrue(challah.waitForExistence(timeout: 5))
        challah.press(forDuration: 1)
        app.buttons["Edit"].firstMatch.tap()
        let quantity = app.textFields["None"].firstMatch
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        quantity.tap()
        quantity.typeText("2")
        app.steppers.firstMatch.buttons.element(boundBy: 1).tap()
        save("ui-shopping-edit")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'חלה' AND label CONTAINS '3'")).firstMatch.waitForExistence(timeout: 5), "the quantity wasn't saved")
        save("ui-shopping-edited")
        // Typed by hand, one after the other.
        let add = app.textFields["הוספת פריט…"].firstMatch
        add.tap()
        add.typeText("במבה\n")
        add.typeText("סבון\n")
        XCTAssertTrue(app.buttons["סבון"].waitForExistence(timeout: 3) && app.buttons["במבה"].exists, "the typed items aren't there")
        save("ui-shopping-typing")
        app.buttons["סיום"].tap()
        // No key in the demo: under Other.
        XCTAssertTrue(app.staticTexts["אחר"].firstMatch.waitForExistence(timeout: 5))
        save("ui-shopping-typed")
        app.buttons["Add to list"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Skip Duplicates"].waitForExistence(timeout: 3))
        save("ui-shopping-append")
        app.terminate()

        app.launchArguments = ["-demo", "-open", "settings"]
        app.launch()
        let ask = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Ask about anything'")).firstMatch
        for _ in 0..<4 where !ask.exists || !ask.isHittable { app.swipeUp() }
        XCTAssertEqual(ask.value as? String, "1", "asking about anything isn't on by default")
        save("ui-shopping-setting")
        let claude = app.buttons["Claude"].firstMatch
        for _ in 0..<6 where !claude.exists || !claude.isHittable { app.swipeDown() }
        claude.tap()
        XCTAssertTrue(app.secureTextFields["Claude API key"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["Model"].firstMatch.value as? String, "claude-opus-5-5")
        save("ui-settings-claude")
        app.terminate()

        app.launchArguments = ["-demo", "-open", "shopping"]
        app.launch()
        let row = app.staticTexts["Shopping list"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let apples = app.buttons["Apples"].firstMatch, milk = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Milk'")).firstMatch
        XCTAssertTrue(apples.waitForExistence(timeout: 5))
        apples.tap()
        XCTAssertTrue(app.staticTexts["Done (1)"].waitForExistence(timeout: 3))
        milk.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 3))
        save("ui-shopping-undo")
        app.buttons["Undo"].tap()
        XCTAssertTrue(milk.waitForExistence(timeout: 3))
        sleep(5)
        XCTAssertTrue(milk.exists, "the list went although the last tick was undone")
        milk.tap()
        XCTAssertTrue(app.navigationBars["Shopping"].waitForExistence(timeout: 8), "a finished list didn't go")
        XCTAssertFalse(app.staticTexts["Shopping list"].exists)
        save("ui-shopping-finished")

        // A list typed by hand: empty and ready to type in, and it stays.
        app.buttons["New list"].firstMatch.tap()
        app.buttons["Type a List"].firstMatch.tap()
        let item = app.textFields["Add item…"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard isn't open on an empty list")
        sleep(5)
        XCTAssertTrue(item.exists, "the empty list went")
        item.typeText("Bread\n")
        XCTAssertTrue(app.buttons["Bread"].waitForExistence(timeout: 3))
        save("ui-shopping-by-hand")
    }

    /** A tapped notification opens its list, whether the app was in the background or closed. */
    func testNotificationOpensItsList() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for closed in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-demo", "-open", "shoppingNotify"]
            app.launch()
            let allow = springboard.buttons["Allow"].firstMatch
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            sleep(1)
            XCUIDevice.shared.press(.home)
            if closed { app.terminate() }
            let banner = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'shopping list needs you'")).firstMatch
            XCTAssertTrue(banner.waitForExistence(timeout: 15), "no notification")
            banner.tap()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            XCTAssertTrue(app.staticTexts["1 או 7 ק״ג?"].firstMatch.waitForExistence(timeout: 8), closed ? "closed: the list didn't open" : "the list didn't open")
            sleep(2)
            XCTAssertEqual(app.state, .runningForeground, "crashed")
        }
    }
}
