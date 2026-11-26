import XCTest

extension XCTestCase {
    /// After onboarding, iOS asks for Photos access — on CI sometimes many seconds after the tap. Approve the
    /// prompt whenever it shows up, until `home` appears. (A prompt left on screen would otherwise be dismissed
    /// with "Don't Allow" by XCTest's default interruption handler in the next test.)
    @MainActor
    func waitForHome(_ home: XCUIElement, timeout: TimeInterval = 40) -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = ["Allow Full Access", "Allow Access to All Photos", "אפשר גישה מלאה", "Allow", "OK", "אפשר", "אישור"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if home.exists { return true }
            let alert = springboard.alerts.firstMatch
            if alert.exists, let label = allow.first(where: { alert.buttons[$0].exists }) {
                alert.buttons[label].tap()
            }
            sleep(1)
        }
        return home.exists
    }
}
