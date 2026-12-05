import XCTest

/// The App Store screenshots: taps through the app in the simulator, against a demo Talon
/// set up by the "screenshots" job in .github/workflows/ci.yml (see ios/Screenshots/README.md).
/// The app is the screenshots build, which signs in by itself with the TALON_SHOT_* values
/// (ScreenshotSignIn.swift). Each test starts the app again, so one that fails does not stop
/// the others.
final class Screenshots: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        for key in ["TALON_SHOT_SERVER", "TALON_SHOT_SECOND", "TALON_SHOT_USER", "TALON_SHOT_PASSWORD",
                    "TALON_SHOT_PIN", "TALON_SHOT_ID"] {
            app.launchEnvironment[key] = env[key]
        }
        // iOS questions that block a tap (photos, notifications): allowed
        addUIInterruptionMonitor(withDescription: "Allow") { alert in
            for label in ["Allow Full Access", "Allow"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Files"].waitForExistence(timeout: 30), "not signed in")
    }

    func test1Folder() {
        openSummer()
        sleep(4)                                    // the picture previews
        shot("1-folder")
    }

    func test2Viewer() {
        openSummer()
        tap("Lighthouse.jpg")
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10), "viewer not open")
        sleep(4)
        shot("2-viewer")
    }

    func test3Menu() {
        openSummer()
        sleep(3)
        row("Harbour.jpg").press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Save to Photos"].waitForExistence(timeout: 5), "no menu")
        sleep(2)
        shot("3-menu")
    }

    func test4Select() {
        openSummer()
        sleep(3)
        let select = app.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5), "no Select button")
        select.tap()
        sleep(1)
        for name in ["Beach.jpg", "Blossom.jpg", "Bridge at night.jpg", "Coast.jpg"] {
            tap(name)
        }
        sleep(1)
        shot("4-select")
    }

    func test5Backup() {
        app.tabBars.buttons["Photos"].tap()
        // the Photos tab asks for the photo library first: wait for the question and allow it
        allow("Allow Full Access", within: 20)
        XCTAssertTrue(gone(app.staticTexts["No access to your photos"], within: 10), "no access to the photos")
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Folder'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "no Folder row")
        folder.tap()
        XCTAssertTrue(app.navigationBars["Choose a folder"].waitForExistence(timeout: 10), "no folder picker")
        tap("Media")
        tap("Photos")
        let use = app.buttons["Use Photos"]
        XCTAssertTrue(use.waitForExistence(timeout: 10), "no Use Photos")
        use.tap()
        let start = app.buttons["Back up now"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "no Back up now")
        start.tap()
        XCTAssertTrue(app.staticTexts["All photos are backed up"].waitForExistence(timeout: 240), "backup not done")
        let automatic = app.switches["Backup Automatically"]
        if automatic.exists, automatic.value as? String == "0" {
            automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()   // the switch itself
            allow("Allow", within: 10)                  // notifications
        }
        sleep(2)
        shot("5-backup")
    }

    func test6Addresses() {
        app.tabBars.buttons["Settings"].tap()
        tap("Home & away")
        XCTAssertTrue(app.staticTexts["In use"].waitForExistence(timeout: 30), "no address in use")
        sleep(1)
        shot("6-addresses")
    }

    func test7Deleted() {
        let bin = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recently deleted'")).firstMatch
        XCTAssertTrue(bin.waitForExistence(timeout: 15), "no bin button")
        bin.tap()
        XCTAssertTrue(app.navigationBars["Recently deleted"].waitForExistence(timeout: 10), "bin not open")
        sleep(3)
        shot("7-deleted")
    }

    // MARK: helpers

    private func openSummer() {
        tap("Media")
        tap("Photos")
        tap("Summer 2026")
        XCTAssertTrue(row("Bike.jpg").waitForExistence(timeout: 15), "Summer 2026 not listed")
    }

    /// a row of the list on screen, by its name: its label is the name, or the name followed by
    /// details ("Bike.jpg, 18 Jul 2026, 34 KB"), or it holds a text with the name
    private func row(_ name: String) -> XCUIElement {
        let match = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ",")
        let direct = app.cells.matching(match).firstMatch
        return direct.exists ? direct : app.cells.containing(match).firstMatch
    }

    private func tap(_ name: String) {
        var e = row(name)
        if !e.waitForExistence(timeout: 15) { e = row(name) }      // the list loaded meanwhile
        XCTAssertTrue(e.waitForExistence(timeout: 5), "\(name) not found")
        e.tap()
    }

    /// waits for an iOS question (shown by SpringBoard) and taps its button
    private func allow(_ label: String, within seconds: TimeInterval) {
        let b = springboard.buttons[label].firstMatch
        if b.waitForExistence(timeout: seconds) {
            b.tap()
            XCTAssertTrue(gone(b, within: 5), "\(label) still shown")
        }
    }

    private func gone(_ e: XCUIElement, within seconds: TimeInterval) -> Bool {
        let wait = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)
        return XCTWaiter().wait(for: [wait], timeout: seconds) == .completed
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
