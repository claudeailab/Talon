import UIKit
import XCTest

/// The App Store screenshots: taps through the app in the simulator, against a demo Talon
/// set up by the "screenshots" job in .github/workflows/ci.yml (see ios/Screenshots/README.md).
/// Each test starts the app again, so one that fails does not stop the others.
final class Screenshots: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        app.launch()
    }

    /// Signs in the first time (the account is kept for the later tests).
    func test0Connect() {
        let server = app.textFields["https://192.168.1.50"]
        guard server.waitForExistence(timeout: 10) else { return }     // signed in already
        server.tap()
        server.typeText("nas.example.com")
        app.textFields["User name"].tap()
        app.textFields["User name"].typeText("alice")
        enterPassword("talon")
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.isEnabled, "the password was not typed")
        connect.tap()
        let trust = app.alerts.buttons["Trust"]
        XCTAssertTrue(trust.waitForExistence(timeout: 20), "no trust question")
        trust.tap()
        XCTAssertTrue(app.tabBars.buttons["Files"].waitForExistence(timeout: 20), "not signed in")
    }

    func test1Folder() {
        openSummer()
        sleep(4)                                    // the picture previews
        shot("1-folder")
    }

    func test2Viewer() {
        openSummer()
        tap("Lighthouse.jpg")
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 10))
        sleep(4)
        shot("2-viewer")
    }

    func test3Menu() {
        openSummer()
        sleep(3)
        row("Harbour.jpg").press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Save to Photos"].waitForExistence(timeout: 5))
        sleep(2)
        shot("3-menu")
    }

    func test4Select() {
        openSummer()
        sleep(3)
        app.buttons["Select"].tap()
        for name in ["Beach.jpg", "Blossom.jpg", "Bridge at night.jpg", "Coast.jpg"] {
            tap(name)
        }
        sleep(1)
        shot("4-select")
    }

    func test5Backup() {
        app.tabBars.buttons["Photos"].tap()
        allowAlerts()
        let folder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Folder'")).firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        if !app.staticTexts["All photos are backed up"].exists {
            folder.tap()
            XCTAssertTrue(app.navigationBars["Choose a folder"].waitForExistence(timeout: 10))
            tap("Media")
            tap("Photos")
            let use = app.buttons["Use Photos"]
            XCTAssertTrue(use.waitForExistence(timeout: 10))
            use.tap()
            app.buttons["Back up now"].tap()
            allowAlerts()
            XCTAssertTrue(app.staticTexts["All photos are backed up"].waitForExistence(timeout: 240), "backup not done")
        }
        let automatic = app.switches["Backup Automatically"]
        if automatic.value as? String == "0" {
            automatic.tap()
            allowAlerts()
        }
        sleep(2)
        shot("5-backup")
    }

    func test6Addresses() {
        app.tabBars.buttons["Settings"].tap()
        tap("Home & away")
        let field = app.textFields["https://192.168.1.50"]
        if field.waitForExistence(timeout: 5) {
            field.tap()
            field.typeText("192.168.1.50")
            app.buttons["Check and add"].tap()
            let trust = app.alerts.buttons["Trust"]
            XCTAssertTrue(trust.waitForExistence(timeout: 20), "no trust question")
            trust.tap()
        }
        XCTAssertTrue(app.staticTexts["In use"].waitForExistence(timeout: 30), "home address not in use")
        sleep(1)
        shot("6-addresses")
    }

    func test7Deleted() {
        let bin = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recently deleted'")).firstMatch
        XCTAssertTrue(bin.waitForExistence(timeout: 15))
        bin.tap()
        XCTAssertTrue(app.navigationBars["Recently deleted"].waitForExistence(timeout: 10))
        sleep(3)
        shot("7-deleted")
    }

    // MARK: helpers

    private func openSummer() {
        XCTAssertTrue(app.tabBars.buttons["Files"].waitForExistence(timeout: 15), "not signed in")
        tap("Media")
        tap("Photos")
        tap("Summer 2026")
        XCTAssertTrue(row("Bike.jpg").waitForExistence(timeout: 15))
    }

    /// a row of the list on screen: its name, or its name followed by details ("Bike.jpg, 34 KB")
    private func row(_ text: String) -> XCUIElement {
        let match = NSPredicate(format: "label == %@ OR label BEGINSWITH %@", text, text + ",")
        return app.collectionViews.descendants(matching: .any).matching(match).firstMatch
    }

    private func tap(_ text: String) {
        let e = row(text)
        XCTAssertTrue(e.waitForExistence(timeout: 15), "\(text) not found")
        e.tap()
    }

    /// iOS questions (photos, notifications): allowed
    private func allowAlerts() {
        for label in ["Allow Full Access", "Allow Access to All Photos", "Allow"] {
            let b = springboard.buttons[label]
            if b.waitForExistence(timeout: 2) { b.tap() }
        }
    }

    /// The simulator sometimes drops keys typed into a password field: type it again, or paste it.
    private func enterPassword(_ text: String) {
        let field = app.secureTextFields["Password"]
        for attempt in 0..<3 {
            field.tap()
            sleep(1)
            if attempt < 2 {
                field.typeText(text)
            } else {
                UIPasteboard.general.string = text
                field.press(forDuration: 1.2)
                let paste = app.menuItems["Paste"]
                if paste.waitForExistence(timeout: 3) { paste.tap() }
            }
            sleep(1)
            if app.buttons["Connect"].isEnabled { return }
        }
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["SHOTS"] {
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
