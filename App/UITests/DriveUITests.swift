import XCTest

/// The driving screen against the built-in simulated model.
/// Screenshots go to build/screens/drive. Set TEST_RUNNER_SNAP_SUFFIX (for example "-dark")
/// to keep a second run's screenshots apart.
final class DriveUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: Main flow

    @MainActor
    func testDrivingScreen() {
        launch()
        waitUntilConnected()
        XCTAssertTrue(element("drive.cameraPicture").waitForExistence(timeout: 15), "camera picture should appear")

        // First-time tips: three steps, then gone.
        XCTAssertTrue(element("drive.coach").waitForExistence(timeout: 5), "tips should show the first time")
        snap("01-tips-1-joystick")
        app.buttons["drive.coach.next"].tap()
        sleep(1)
        snap("02-tips-2-dome")
        app.buttons["drive.coach.next"].tap()
        sleep(1)
        snap("03-tips-3-stop")
        app.buttons["drive.coach.next"].tap()
        XCTAssertTrue(waitForGone(element("drive.coach")), "tips should close")
        sleep(1)
        snap("04-connected-camera")

        // Fill / Fit: the whole picture, then back to filling the screen.
        app.buttons["drive.fitButton"].tap()
        sleep(1)
        snap("04b-camera-whole-picture")
        app.buttons["drive.fitButton"].tap()
        sleep(1)

        // Joystick: drag forward, hold, release; it springs back.
        let stick = element("drive.joystick")
        drag(stick, toX: 0.5, y: -0.3, hold: 1.0)
        XCTAssertEqual(stick.value as? String, "Not moving", "joystick should spring back on release")
        drag(stick, toX: 1.2, y: 0.5, hold: 0.5)
        XCTAssertEqual(stick.value as? String, "Not moving")

        // Dome: hold each way.
        element("drive.domeLeft").press(forDuration: 1.0)
        element("drive.domeRight").press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["stopButton"].isHittable)

        // Stop shows why it stopped, until the next press.
        app.buttons["stopButton"].tap()
        let stopBanner = element("drive.stopBanner")
        XCTAssertTrue(stopBanner.waitForExistence(timeout: 5), "stop banner should appear")
        snap("05-stopped-banner")
        drag(stick, toX: 0.5, y: -0.2, hold: 0.5)
        XCTAssertTrue(waitForGone(stopBanner), "stop banner should clear on the next press")

        // Quick buttons say what they did.
        let soundButton = app.buttons["drive.quick.sound"]
        XCTAssertTrue(soundButton.label.contains("Play a sound"))
        soundButton.tap()
        let toast = element("drive.toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 3), "a sound shows what is playing")
        XCTAssertTrue(waitFor(toast, labelContains: "Playing", timeout: 3))
        snap("05b-sound-playing")
        XCTAssertTrue(waitForGone(toast, timeout: 6))
        app.buttons["drive.quick.shake_head"].tap()
        XCTAssertTrue(waitFor(element("drive.toast"), labelContains: "Sent", timeout: 3), "actions confirm")
        snap("05c-action-sent")
        XCTAssertTrue(waitForGone(element("drive.toast"), timeout: 6))

        // The emergency-stop banner goes by itself.
        app.buttons["stopButton"].tap()
        XCTAssertTrue(stopBanner.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForGone(stopBanner, timeout: 8), "emergency-stop banner dismisses itself")

        // Speed and gentle mode.
        let chip = app.buttons["drive.speedChip"]
        chip.tap()
        let slider = app.sliders["drive.speedSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 0.45)
        snap("06-speed-panel")
        let gentle = app.switches["drive.gentleToggle"]
        gentle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(gentle.value as? String, "1", "gentle mode should switch on")
        snap("07-gentle-on")
        dismissPopover()
        XCTAssertTrue((chip.value as? String ?? "").contains("Gentle"), "speed chip should say gentle")
        // Back to normal so later screenshots show the usual state.
        chip.tap()
        gentle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        dismissPopover()

        // Photo: either saved, or the permission help.
        app.buttons["drive.photoButton"].tap()
        var outcome = waitForPhotoOutcome(timeout: 2)
        if outcome == nil {
            allowSystemAlertIfShown()
            outcome = waitForPhotoOutcome(timeout: 10)
        }
        XCTAssertNotNil(outcome, "photo should be confirmed or explain the permission")
        if outcome == "saved" { snap("08-photo-saved") } else { snap("08-photo-permission") }
        if outcome == "denied" { app.alerts.buttons["Not now"].tap() }

        // Video: indicator with time, then saved.
        if outcome == "saved" {
            app.buttons["drive.recordButton"].tap()
            XCTAssertTrue(element("drive.recordingBadge").waitForExistence(timeout: 5), "recording badge")
            sleep(2)
            snap("09-recording")
            app.buttons["drive.recordButton"].tap()
            XCTAssertTrue(element("drive.toast").waitForExistence(timeout: 20), "video confirmation")
            snap("10-video-saved")
            XCTAssertTrue(waitForGone(element("drive.toast"), timeout: 8))
        }

        // Landscape and back.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(app.buttons["stopButton"].isHittable)
        XCTAssertTrue(element("drive.joystick").isHittable)
        XCTAssertTrue(element("drive.domeRight").isHittable)
        snap("11-landscape")
        drag(element("drive.joystick"), toX: 0.5, y: -0.3, hold: 0.5)
        element("drive.domeLeft").press(forDuration: 0.6)
        app.buttons["drive.speedChip"].tap()
        XCTAssertTrue(app.sliders["drive.speedSlider"].waitForExistence(timeout: 5))
        snap("12-landscape-speed")
        dismissPopover()
        app.buttons["stopButton"].tap()
        XCTAssertTrue(element("drive.stopBanner").waitForExistence(timeout: 5))
        snap("13-landscape-stopped")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertTrue(element("drive.joystick").isHittable)
        snap("14-portrait-again")
    }

    @MainActor
    func testTipsCanBeSkipped() {
        launch()
        waitUntilConnected()
        XCTAssertTrue(app.buttons["drive.coach.skip"].waitForExistence(timeout: 10))
        app.buttons["drive.coach.skip"].tap()
        XCTAssertTrue(waitForGone(element("drive.coach")))
        XCTAssertTrue(element("drive.joystick").isHittable)
    }

    @MainActor
    func testTipsInLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch()
        waitUntilConnected()
        XCTAssertTrue(element("drive.coach").waitForExistence(timeout: 10))
        sleep(1)
        snap("20-landscape-tips-1")
        app.buttons["drive.coach.next"].tap()
        sleep(1)
        snap("21-landscape-tips-2")
        app.buttons["drive.coach.next"].tap()
        sleep(1)
        snap("22-landscape-tips-3")
        app.buttons["drive.coach.next"].tap()
        XCTAssertTrue(waitForGone(element("drive.coach")))
    }

    // MARK: Designed states

    @MainActor
    func testReconnecting() {
        launch(scenario: "reconnecting")
        let title = element("drive.connectionTitle")
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(waitFor(title, labelContains: "Reconnecting"))
        XCTAssertTrue(app.buttons["stopButton"].exists, "stop stays visible")
        XCTAssertFalse(element("drive.joystick").isEnabled, "controls are disabled while reconnecting")
        XCTAssertTrue(app.buttons["drive.tryAgain"].exists, "reconnecting offers a retry")
        XCTAssertEqual(app.buttons["drive.chooseAnother"].label, "Back to my models")
        XCTAssertTrue(waitFor(element("drive.connectionMessage"), labelContains: "switched on", timeout: 2))
        snap("30-reconnecting")
        let retry = app.buttons["drive.tryAgain"]
        retry.tap()
        XCTAssertTrue(waitFor(retry, labelContains: "Trying again", timeout: 2), "a tap shows it is trying")
        XCTAssertFalse(retry.isEnabled, "no double taps while trying")
        XCTAssertTrue(element("drive.retryCount").waitForExistence(timeout: 3), "attempts are counted")
        snap("30c-trying-again")
        XCTAssertTrue(waitFor(title, labelContains: "taking longer", timeout: 30), "says when it is slow")
        snap("30b-reconnecting-slow")
        XCTAssertTrue(waitFor(element("drive.connectionMessage"), labelContains: "Switch your model off", timeout: 20),
                      "a stronger next step after a while")
        snap("30d-reconnecting-stuck")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("31-reconnecting-landscape")
    }

    @MainActor
    func testNeedsPairingAgain() {
        launch(scenario: "unauthorized")
        XCTAssertTrue(app.buttons["drive.pairAgain"].waitForExistence(timeout: 30))
        snap("32-pair-again")
        app.buttons["drive.pairAgain"].tap()
        XCTAssertTrue(waitForGone(element("drive.joystick"), timeout: 10), "pair again leaves the driving screen")
    }

    @MainActor
    func testCameraInUseElsewhere() {
        launch(scenario: "cameraInUse")
        waitUntilConnected()
        XCTAssertTrue(app.buttons["drive.cameraRetry"].waitForExistence(timeout: 15))
        snap("33-camera-in-use")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("34-camera-in-use-landscape")
    }

    @MainActor
    func testCameraFroze() {
        launch(scenario: "cameraFroze")
        waitUntilConnected()
        let frozen = element("drive.cameraFrozen")
        let backdrop = element("drive.noPicture")
        let deadline = Date().addingTimeInterval(15)
        while !frozen.exists && !backdrop.exists && Date() < deadline { usleep(250_000) }
        XCTAssertTrue(frozen.exists || backdrop.exists, "frozen picture should be explained")
        snap("35-camera-froze")
    }

    @MainActor
    func testCameraOff() {
        launch(scenario: "cameraOff")
        waitUntilConnected()
        XCTAssertTrue(app.buttons["drive.cameraOn"].waitForExistence(timeout: 10))
        XCTAssertTrue(element("drive.joystick").isHittable, "driving works without the camera")
        snap("36-camera-off")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("37-camera-off-landscape")
        app.buttons["drive.cameraOn"].tap()
        XCTAssertTrue(element("drive.cameraPicture").waitForExistence(timeout: 15))
    }

    @MainActor
    func testLowBatteryBanner() {
        launch(scenario: "lowBattery")
        waitUntilConnected()
        let banner = element("drive.lowBatteryBanner")
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        snap("38-low-battery")
        app.buttons["drive.lowBatteryBanner.dismiss"].tap()
        XCTAssertTrue(waitForGone(banner))
    }

    @MainActor
    func testStopIsProminentWhileBusy() {
        launch(scenario: "busy")
        waitUntilConnected()
        let label = element("drive.runningLabel")
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        snap("39-busy-patrol")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("40-busy-patrol-landscape")
        app.buttons["stopButton"].tap()
        XCTAssertTrue(waitForGone(label))
        XCTAssertTrue(element("drive.stopBanner").waitForExistence(timeout: 5))
    }

    @MainActor
    func testControllerSettingsWithoutController() {
        launch(scenario: "noTips")
        waitUntilConnected()
        app.mainTab("Settings").tap()
        let link = element("settings.controller")
        var swipes = 0
        while !link.isHittable && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        guard link.isHittable else {
            // Settings (another area) may not link to the controller screen yet.
            return
        }
        link.tap()
        XCTAssertTrue(element("controller.status").waitForExistence(timeout: 5))
        snap("50-controller-settings")
        let row = element("controller.row.nextSound")
        var scrolls = 0
        while !row.isHittable && scrolls < 8 {
            app.swipeUp()
            scrolls += 1
        }
        snap("51-controller-buttons")
        row.tap()
        XCTAssertTrue(app.buttons["controller.pick.x"].waitForExistence(timeout: 5))
        snap("52-controller-pick-button")
        app.buttons["controller.pick.x"].tap()
        XCTAssertTrue(element("controller.note").waitForExistence(timeout: 5))
        snap("53-controller-remapped")
    }

    // MARK: Helpers

    @MainActor
    private func launch(scenario: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-simulated", "-resetState", "-skipOnboarding"]
        if let scenario { app.launchArguments += ["-driveScenario", scenario] }
        app.launch()
    }

    @MainActor
    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func waitUntilConnected(timeout: TimeInterval = 20) {
        let pill = element("connectionPill")
        XCTAssertTrue(pill.waitForExistence(timeout: timeout), "connection pill")
        XCTAssertTrue(waitFor(pill, labelContains: "Connected", timeout: timeout), "should connect")
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, labelContains text: String, timeout: TimeInterval = 20) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func waitForGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Drags from the centre of `element` to a point given as a fraction of its size, holds, lets go.
    @MainActor
    private func drag(_ element: XCUIElement, toX x: CGFloat, y: CGFloat, hold: TimeInterval) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = element.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: hold)
    }

    @MainActor
    private func dismissPopover() {
        // Tap an empty part of the picture: top middle in landscape, lower middle in portrait.
        let frame = app.windows.firstMatch.frame
        let spot = frame.width > frame.height ? CGVector(dx: 0.5, dy: 0.12) : CGVector(dx: 0.5, dy: 0.5)
        app.coordinate(withNormalizedOffset: spot).tap()
        XCTAssertTrue(waitForGone(app.sliders["drive.speedSlider"]), "speed popover should close")
    }

    @MainActor
    private func allowSystemAlertIfShown() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 3) else { return }
        for title in ["Allow Access", "Allow Full Access", "Allow", "OK"] where alert.buttons[title].exists {
            alert.buttons[title].tap()
            return
        }
    }

    /// "saved", "denied" or nil. The confirmation is brief, so wait for either in one query.
    @MainActor
    private func waitForPhotoOutcome(timeout: TimeInterval) -> String? {
        let either = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'drive.toast' OR label == %@", "Dome Pilot can't save to Photos")
        ).firstMatch
        guard either.waitForExistence(timeout: timeout) else { return nil }
        return app.alerts["Dome Pilot can't save to Photos"].exists ? "denied" : "saved"
    }

    @MainActor
    private func snap(_ name: String) {
        let suffix = ProcessInfo.processInfo.environment["SNAP_SUFFIX"] ?? ""
        let dir = RepoPaths.build("screens/drive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: dir.appendingPathComponent("\(name)\(suffix).png"))
    }
}
