import XCTest

/// Captures the screenshots used in the README.
///
/// Kept as a test rather than a manual chore so the images can be regenerated
/// from a single command whenever the interface changes, instead of slowly
/// drifting out of date. Runs against ``MockCaptureEngine``, so the previews are
/// the placeholder gradients rather than live video — which is unavoidable in
/// the Simulator, and still shows every control and layout truthfully.
final class ScreenshotTests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false

        app = XCUIApplication()
        app.launchArguments = ["-DCSUseMockCamera", "-DCSResetSettings", "-DCSGrantPermissions"]
        app.launch()
    }

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    func testCaptureReadmeScreenshots() throws {
        try XCTSkipUnless(
            app.buttons["recordButton"].waitForExistence(timeout: 15),
            "Camera screen unavailable"
        )

        app.buttons["layout.solo"].tap()
        attach(named: "01-solo")

        app.buttons["layout.frontFullscreen"].tap()
        Thread.sleep(forTimeInterval: 1.0)
        attach(named: "02-front-pip")

        app.buttons["layout.rearFullscreen"].tap()
        Thread.sleep(forTimeInterval: 1.0)
        attach(named: "03-rear-pip")

        app.buttons["layout.solo"].tap()
        app.buttons["recordButton"].tap()
        Thread.sleep(forTimeInterval: 2.0)
        attach(named: "04-recording")
        app.buttons["recordButton"].tap()
        Thread.sleep(forTimeInterval: 1.0)

        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        attach(named: "05-settings")
    }

    private func attach(named name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        // Without this the attachment is discarded for a passing test.
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
