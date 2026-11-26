import XCTest

/// Smart organize end to end on the simulator library that CI seeds from TestMedia/.
/// The seed includes a near-duplicate (test-13 = smaller copy of test-03), a blurred copy (test-14)
/// and GPS-tagged photos: six at home in Tel Aviv and a three-day trip to Athens.
@MainActor
final class OrganizeUITests: XCTestCase {
    private lazy var app: XCUIApplication = {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        return app
    }()

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func acceptSystemAlert(timeout: TimeInterval = 5) -> Bool {
        let labels = ["Allow Full Access", "Allow Access to All Photos", "Delete", "Modify", "Allow", "OK",
                      "אפשר גישה מלאה", "מחק", "שנה", "אפשר", "אישור"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for source in [app, springboard] {
            let alert = source.alerts.firstMatch
            if alert.waitForExistence(timeout: timeout) {
                for label in labels where alert.buttons[label].exists {
                    alert.buttons[label].tap()
                    return true
                }
                let buttons = alert.buttons
                if buttons.count > 0 {
                    buttons.element(boundBy: buttons.count - 1).tap()
                    return true
                }
            }
        }
        return false
    }

    func testSmartOrganizeFlow() throws {
        app.launch()

        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        next.tap(); next.tap(); next.tap()

        let card = app.buttons["home.organize"]
        XCTAssertTrue(waitForHome(card), "home should offer smart organize")
        sleep(1)
        snap("20-home-with-organize")
        card.tap()

        let start = app.buttons["organize.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        sleep(2)
        snap("21-organize-intro")
        start.tap()

        // The UI-test build slows the scan down so it can be captured mid-way. A screenshot doesn't
        // query the app, so it never waits for the busy scan screen to become idle.
        sleep(7)
        snap("22-organize-scanning")

        let done = app.staticTexts["organize.doneTitle"]
        XCTAssertTrue(done.waitForExistence(timeout: 240), "the scan should finish and show the review")
        sleep(1)
        snap("23-organize-done")

        // The planted near-duplicate and blurred copy must be suggested for deletion.
        let delete = app.buttons["organize.delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "the duplicate and the blurry copy should be found")
        // SwiftUI wraps interpolated values in invisible direction marks (U+2068 / U+2069).
        let label = delete.label.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
        XCTAssertTrue(label.hasPrefix("מחק 2 "), "exactly the two planted photos: \(label)")

        let album = app.buttons.matching(identifier: "organize.album").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.tap()
        let close = app.buttons["album.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        sleep(1)
        snap("24-organize-album")
        close.tap()

        let create = app.buttons["organize.createAlbums"]
        if create.waitForExistence(timeout: 3) && create.isEnabled {
            create.tap()
            acceptSystemAlert(timeout: 3)
            expectation(for: NSPredicate(format: "label CONTAINS 'נוצרו'"), evaluatedWith: create)
            waitForExpectations(timeout: 15)
            snap("25-organize-albums-created")
        }

        delete.tap()
        acceptSystemAlert(timeout: 8)
        let celebrate = app.buttons["celebration.done"]
        XCTAssertTrue(celebrate.waitForExistence(timeout: 20), "celebration should appear after deleting")
        sleep(1)
        snap("26-organize-celebration")
        celebrate.tap()

        XCTAssertTrue(app.buttons["home.organize"].waitForExistence(timeout: 10))
        sleep(1)
        snap("27-home-after-organize")

        // Settings → privacy policy (reachable from the app, as the App Store requires).
        app.buttons["הגדרות"].tap()
        // A NavigationLink in a settings list is a cell, not a button, on recent iOS: match any element type.
        let privacy = app.descendants(matching: .any).matching(identifier: "settings.privacy").firstMatch
        // The link is at the bottom of the settings list, half off screen at first: scroll it fully into view.
        app.swipeUp()
        sleep(1)
        for _ in 0..<3 where !(privacy.exists && privacy.isHittable) {
            app.swipeUp()
            sleep(1)
        }
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        privacy.tap()
        sleep(2)
        snap("28-privacy-policy")
        // Section titles are headers for VoiceOver, so match the page by its title (or any element type).
        let opened = app.navigationBars["מדיניות פרטיות"].waitForExistence(timeout: 5)
            || app.descendants(matching: .any)["בקצרה"].waitForExistence(timeout: 3)
        XCTAssertTrue(opened, "the privacy policy page should open from Settings")
    }
}
