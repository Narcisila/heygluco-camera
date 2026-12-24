import XCTest

/// End-to-end tests driven against ``MockCaptureEngine``.
///
/// `AVCaptureMultiCamSession` does not exist in the Simulator, so these would be
/// impossible without the mock — which is most of the reason it exists. What
/// they verify is the interface layer: that controls are reachable, that state
/// transitions land where they should, and that nothing crashes on rotation or
/// backgrounding.
final class CameraUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    /// Launches straight to the camera, with permissions reported as granted.
    ///
    /// Driving the real system permission alerts would make every test in this
    /// file depend on the flakiest thing in UI testing. The gate itself is
    /// covered separately by ``launchAtPermissionGate()``.
    @discardableResult
    private func launchAtCamera() -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = ["-DCSUseMockCamera", "-DCSResetSettings", "-DCSGrantPermissions"]
        app.launch()
        return app.otherElements["cameraScreen"]
    }

    /// Launches without the permission grant, so the gate is what appears.
    @discardableResult
    private func launchAtPermissionGate() -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = ["-DCSUseMockCamera", "-DCSResetSettings"]
        app.launch()
        return app.otherElements["permissionGate"]
    }

    // MARK: - Tests

    func testLaunchesToThePermissionGateWhenAccessHasNotBeenGranted() {
        let gate = launchAtPermissionGate()
        XCTAssertTrue(gate.waitForExistence(timeout: 10), "The permission gate did not appear")
        XCTAssertTrue(
            app.buttons["permissions.continue"].exists,
            "The gate offered no way to grant access"
        )
    }

    func testLaunchesToTheCameraOnceAccessIsGranted() {
        let camera = launchAtCamera()
        XCTAssertTrue(camera.waitForExistence(timeout: 10), "The camera screen did not appear")
        XCTAssertTrue(app.buttons["recordButton"].waitForExistence(timeout: 5))
    }

    func testRecordButtonStartsAndStopsTheTimer() throws {
        launchAtCamera()

        let recordButton = app.buttons["recordButton"]
        try XCTSkipUnless(recordButton.waitForExistence(timeout: 8), "Camera screen unavailable")

        let timer = app.staticTexts["recordingTimer"]
        XCTAssertFalse(app.buttons["screenButton"].exists)
        XCTAssertFalse(timer.exists, "The timer should be hidden before recording")

        recordButton.tap()
        XCTAssertTrue(timer.waitForExistence(timeout: 3), "The timer should appear once recording")

        if #available(iOS 27.0, *) {
            XCTAssertTrue(app.buttons["screenButton"].waitForExistence(timeout: 3))
        }
        XCTAssertTrue(app.buttons["layout.solo"].isSelected)
        for _ in 0..<2 {
            app.buttons["swapButton"].tap()
            XCTAssertTrue(timer.exists)
            XCTAssertFalse(app.otherElements["pipWindow"].exists)
        }
        recordButton.tap()
        // The timer should disappear again once the recording is finalized.
        XCTAssertTrue(timer.waitForNonExistence(timeout: 6), "The timer outlived the recording")
    }

    func testEveryLayoutCanBeSelected() throws {
        launchAtCamera()

        let picker = app.otherElements["layoutPicker"]
        try XCTSkipUnless(picker.waitForExistence(timeout: 8), "Camera screen unavailable")

        XCTAssertFalse(app.buttons["layout.verticalSplit"].exists)
        XCTAssertFalse(app.buttons["layout.horizontalSplit"].exists)
        for identifier in [
            "layout.solo",
            "layout.frontFullscreen",
            "layout.rearFullscreen",
        ] {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 2), "\(identifier) is missing")
            button.tap()
            XCTAssertTrue(button.isSelected, "\(identifier) did not become selected")
        }
    }

    func testPictureInPictureWindowAppearsOnlyInFullscreenLayouts() throws {
        launchAtCamera()
        try XCTSkipUnless(
            app.otherElements["layoutPicker"].waitForExistence(timeout: 8),
            "Camera screen unavailable"
        )

        app.buttons["layout.rearFullscreen"].tap()
        let window = app.otherElements["pipWindow"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "Expected a picture-in-picture window")

        app.buttons["layout.solo"].tap()
        XCTAssertTrue(
            window.waitForNonExistence(timeout: 4),
            "The picture-in-picture window survived a switch to Solo"
        )
    }

    func testPictureInPictureWindowCanBeDragged() throws {
        launchAtCamera()
        try XCTSkipUnless(
            app.otherElements["layoutPicker"].waitForExistence(timeout: 8),
            "Camera screen unavailable"
        )

        app.buttons["layout.rearFullscreen"].tap()
        let window = app.otherElements["pipWindow"]
        XCTAssertTrue(window.waitForExistence(timeout: 3))

        let before = window.frame
        // Coordinate-to-coordinate rather than element-to-element: the target is
        // an empty area of the preview, not another element.
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let destination = app.otherElements["cameraScreen"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.55))
        start.press(forDuration: 0.1, thenDragTo: destination)

        // The window must move, and must still be fully on screen afterwards.
        let after = window.frame
        XCTAssertNotEqual(before.origin, after.origin, "The window did not move")
        XCTAssertTrue(app.frame.contains(after), "The window was dragged off screen")
    }

    func testSettingsOpenAndPersistAChange() throws {
        launchAtCamera()

        let settingsButton = app.buttons["settingsButton"]
        try XCTSkipUnless(settingsButton.waitForExistence(timeout: 8), "Camera screen unavailable")

        settingsButton.tap()
        // Asserting on a concrete control rather than the sheet's container: a
        // presented NavigationStack does not reliably surface as a queryable
        // element, but its toolbar button always does.
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 3), "Settings did not open")

        // A toggle above the fold, so the test does not depend on scroll position.
        let mirrorToggle = app.switches["settings.mirror"]
        XCTAssertTrue(mirrorToggle.waitForExistence(timeout: 2))
        let originalValue = mirrorToggle.value as? String
        // Tap the control itself: in a SwiftUI List the row element spans the
        // full width, and a tap on the label side does not flip the toggle.
        mirrorToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()

        app.buttons["settings.done"].tap()
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 3))

        // Reopening must show the new value, not the old one.
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 3))
        XCTAssertTrue(mirrorToggle.waitForExistence(timeout: 2))
        XCTAssertNotEqual(mirrorToggle.value as? String, originalValue)
    }

    func testTorchAndSwapControlsRespond() throws {
        launchAtCamera()

        let swapButton = app.buttons["swapButton"]
        try XCTSkipUnless(swapButton.waitForExistence(timeout: 8), "Camera screen unavailable")

        swapButton.tap()
        XCTAssertTrue(app.otherElements["cameraScreen"].exists, "Swapping cameras dismissed the screen")

        let torch = app.buttons["torchButton"]
        if torch.isEnabled {
            torch.tap()
            XCTAssertTrue(app.otherElements["cameraScreen"].exists)
        }
    }

    func testSurvivesRotationAndBackgrounding() throws {
        launchAtCamera()
        let screen = app.otherElements["cameraScreen"]
        try XCTSkipUnless(screen.waitForExistence(timeout: 8), "Camera screen unavailable")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(screen.waitForExistence(timeout: 3), "Rotation to landscape lost the camera screen")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(screen.waitForExistence(timeout: 3), "Rotation back to portrait lost the camera screen")

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(screen.waitForExistence(timeout: 6), "The camera screen did not return from the background")
    }
}
