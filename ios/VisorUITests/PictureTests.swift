import XCTest

/// Pictures of what `simctl io screenshot` can't reach by itself: the Lock Screen, the expanded
/// Dynamic Island, and the widget on the Home Screen. Attached to the result bundle.
@MainActor
final class PictureTests: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        XCTAssertTrue(app.staticTexts["Fix the checkout bug"].waitForExistence(timeout: 10))
        return app
    }

    func testBoardAndSettings() {
        let app = launch()
        sleep(3)
        keep("board")
        XCTAssertTrue(app.staticTexts["Private session"].exists)
        XCTAssertFalse(app.staticTexts["Draft the offer letter"].exists)
        app.staticTexts["Private session"].tap()
        XCTAssertTrue(app.staticTexts["Draft the offer letter"].waitForExistence(timeout: 3))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Live Activity"].waitForExistence(timeout: 5))
        keep("settings")
        // Every theme is offered, and the choice stays when Settings opens again.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sound'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
        row.tap()
        for t in ["Paper", "Pencil", "Glitch", "Chime", "System"] { XCTAssertTrue(app.buttons[t].waitForExistence(timeout: 3), t) }
        sleep(1)
        keep("sound-menu")
        app.buttons["Glitch"].tap()
        app.buttons["Done"].tap()
        app.buttons["Settings"].tap()
        let chosen = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sound' AND (label CONTAINS 'Glitch' OR value CONTAINS 'Glitch')")).firstMatch
        XCTAssertTrue(chosen.waitForExistence(timeout: 5), app.debugDescription)
        sleep(1)
        keep("sound-chosen")
        chosen.tap()
        app.buttons["Paper"].tap()
    }

    /// The first board with two people's items asks whose to show; Save keeps the answer, and
    /// Settings shows it under the server.
    func testAsksWhoseItemsToShow() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-ask"]
        app.launch()
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        let save = app.buttons["Save"], bens = app.staticTexts["Add dark mode to settings"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(bens.exists, "everyone's until Save")
        keep("person-prompt")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Everyone' OR value CONTAINS 'Everyone'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Ana"].waitForExistence(timeout: 3), app.debugDescription)
        keep("person-menu")
        app.buttons["Ana"].tap()
        XCTAssertTrue(bens.exists)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 3))
        XCTAssertTrue(bens.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Fix the checkout bug"].exists)
        sleep(1)
        keep("person-saved")
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Live Activity"].waitForExistence(timeout: 5))
        app.swipeUp()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Show items for'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), app.debugDescription)
        sleep(1)
        keep("person-settings")
        row.tap()
        app.buttons["Everyone"].firstMatch.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(bens.waitForExistence(timeout: 3))
        XCTAssertFalse(save.exists, "Everyone is an answer too")
    }

    /// The newsletter, idle for three hours, waits under the More line until a tap on it.
    func testMoreLine() {
        let app = launch()
        let more = app.buttons["1 more, idle for more than an hour"], idle = app.staticTexts["Plan next week's newsletter"]
        for _ in 0..<4 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.isHittable)
        XCTAssertFalse(idle.exists)
        keep("more-closed")
        more.tap()
        XCTAssertTrue(idle.waitForExistence(timeout: 3))
        app.swipeUp()
        sleep(1)
        keep("more-open")
        more.tap()
        XCTAssertTrue(idle.waitForNonExistence(timeout: 3))
    }

    /// The sheet opens from Settings on a picture of the app. Nothing is sent.
    func testFeedback() {
        let app = launch()
        app.buttons["Settings"].tap()
        let send = app.buttons["Send feedback"]
        XCTAssertTrue(app.staticTexts["Live Activity"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(app.buttons["Comment"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        sleep(2)
        keep("feedback")
    }

    func testLiveActivity() {
        _ = launch()
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(2)
        keep("island")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.035)).press(forDuration: 1.2)
        sleep(1)
        keep("island-expanded")
        XCUIDevice.shared.press(.home)
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.0))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.8)))
        sleep(2)
        keep("lock-screen")
    }

    /// Against the live relay, with the widget `testWidget` placed: a Discord row opens its thread.
    /// Skipped unless `VISOR_LIVE` is set, because it needs the tailnet.
    func testWidgetOpensDiscord() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VISOR_LIVE"] != nil)
        let app = XCUIApplication()
        app.launch()
        let start = Date()
        let connecting = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Connecting'")).firstMatch
        while connecting.exists, Date().timeIntervalSince(start) < 60 { usleep(300_000) }
        print("CONNECTED after \(Date().timeIntervalSince(start))")
        sleep(5)
        XCUIDevice.shared.press(.home)
        sleep(4)
        keep("live-widget")
        let title = try XCTUnwrap(ProcessInfo.processInfo.environment["VISOR_LIVE"])
        let row = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), springboard.debugDescription)
        row.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        sleep(8)
        keep("live-tapped")
        XCTAssertTrue(safari.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'discord' OR value CONTAINS[c] 'discord.com'")).firstMatch.exists)
    }

    /// Adds the medium widget from the gallery.
    func testWidget() {
        let app = launch()
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(2)
        _ = app
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.72)).press(forDuration: 2)
        let edit = springboard.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), springboard.debugDescription)
        edit.tap()
        springboard.buttons["Add Widget"].firstMatch.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("Visor")
        sleep(2)
        keep("gallery-search")
        let hit = springboard.cells.matching(NSPredicate(format: "label CONTAINS 'Visor'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 5), springboard.debugDescription)
        hit.tap()
        sleep(2)
        keep("widget-small")
        springboard.swipeLeft()
        sleep(2)
        keep("widget-medium")
        springboard.swipeLeft()
        sleep(2)
        keep("widget-large")
        springboard.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget'")).firstMatch.tap()
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(3)
        keep("widget-home")
        let row = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Launch checklist'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), springboard.debugDescription)
        row.tap()
        // The row's page, through Visor: the demo's addresses are example.com/<id>.
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15))
        sleep(3)
        keep("widget-tapped")
    }
}
