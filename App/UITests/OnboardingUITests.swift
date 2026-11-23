import XCTest

/// Walks every setup route against the simulated model and saves a screenshot of each
/// screen state to build/screens/onboarding. Set SCREEN_SUFFIX (TEST_RUNNER_SCREEN_SUFFIX
/// on the xcodebuild command line) to tag a run, for example "dark".
@MainActor
final class OnboardingUITests: XCTestCase {
    private let screenDir = RepoPaths.build("screens/onboarding")

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Helpers

    private var suffix: String {
        ProcessInfo.processInfo.environment["SCREEN_SUFFIX"].map { "-\($0)" } ?? ""
    }

    private func snap(_ name: String) {
        try? FileManager.default.createDirectory(at: screenDir, withIntermediateDirectories: true)
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: screenDir.appendingPathComponent("\(name)\(suffix).png"))
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func launch(reset: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-simulated"] + (reset ? ["-resetState"] : []) + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    private func waitFor(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 15,
                         file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let item = element(app, id)
        XCTAssertTrue(item.waitForExistence(timeout: timeout), "\(id) did not appear", file: file, line: line)
        return item
    }

    private func tap(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 15,
                     file: StaticString = #filePath, line: UInt = #line) {
        let item = waitFor(app, id, timeout: timeout, file: file, line: line)
        if !item.isHittable { app.swipeUp() }
        item.tap()
    }

    /// Presses the given pretend buttons. The panel closes itself after each press, so it is
    /// opened once per button. `snapName` is taken with the panel open, before the last press.
    private func pressPretendButtons(_ app: XCUIApplication, _ ids: [String], snapName: String? = nil) {
        for (index, id) in ids.enumerated() {
            tap(app, "sim.toggle")
            waitFor(app, id)
            if index == ids.count - 1, let snapName { snap(snapName) }
            tap(app, id)
            waitForPanelClosed(app, id)
        }
    }

    private func waitForPanelClosed(_ app: XCUIApplication, _ id: String) {
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: element(app, id))
        waitForExpectations(timeout: 5)
    }

    private func waitForMainTabs(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.waitForMainTab("Drive", timeout: 30), "The main tabs did not appear", file: file, line: line)
    }

    /// Welcome → permission → finding, ending on the finding screen.
    private func goToFinding(_ app: XCUIApplication, snaps: Bool = false, prefix: String = "", expectLooking: Bool = true) {
        waitFor(app, "onboarding.findButton")
        if snaps { snap("\(prefix)01-welcome") }
        tap(app, "onboarding.findButton")
        waitFor(app, "onboarding.permissionContinue")
        if snaps { snap("\(prefix)02-network-permission") }
        tap(app, "onboarding.permissionContinue")
        // The denied screen can replace the looking screen before it is seen.
        if expectLooking { waitFor(app, "onboarding.lookingTitle") }
    }

    /// The whole home Wi-Fi pairing route, used to set up a saved model for later tests.
    private func pairOverWiFi(_ app: XCUIApplication) {
        goToFinding(app)
        tap(app, "onboarding.useFound")
        waitFor(app, "onboarding.lightIsFlashing")
        pressPretendButtons(app, ["sim.pairButton"])
        tap(app, "onboarding.lightIsFlashing")
        waitForMainTabs(app)
    }

    // MARK: 1. Home Wi-Fi with the pair button

    func test1_WiFiPairing() {
        let app = launch()
        goToFinding(app, snaps: true, prefix: "wifi-")
        waitFor(app, "onboarding.useFound")
        snap("wifi-03-found")
        tap(app, "onboarding.useFound")
        waitFor(app, "onboarding.lightIsFlashing")
        snap("wifi-04-pair-button-step")
        tap(app, "onboarding.didntWork")
        waitFor(app, "onboarding.help.done")
        snap("wifi-05-pair-help-sheet")
        tap(app, "onboarding.help.done")
        pressPretendButtons(app, ["sim.pairButton"], snapName: "wifi-06-pretend-panel-open")
        tap(app, "onboarding.lightIsFlashing")
        waitForMainTabs(app)
        snap("wifi-07-connected-main-tabs")
    }

    // MARK: 2. Refused, then retry

    func test2_RefusedThenRetry() {
        let app = launch()
        goToFinding(app)
        tap(app, "onboarding.useFound")
        tap(app, "onboarding.lightIsFlashing")       // the pair button was never pressed
        let title = waitFor(app, "onboarding.problemTitle")
        XCTAssertTrue(title.label.contains("didn't let"), "Unexpected message: \(title.label)")
        snap("refused-01-message")
        tap(app, "onboarding.tryAgain")
        waitFor(app, "onboarding.lightIsFlashing")
        snap("refused-02-press-again")
        pressPretendButtons(app, ["sim.pairButton"])
        tap(app, "onboarding.lightIsFlashing")
        waitForMainTabs(app)
        snap("refused-03-connected")
    }

    // MARK: 3. Direct mode

    func test3_DirectMode() {
        let app = launch()
        goToFinding(app)
        tap(app, "onboarding.notMine")
        waitFor(app, "onboarding.choice.direct")
        sleep(1)
        snap("direct-01-other-ways")
        app.swipeUp()
        tap(app, "onboarding.choice.direct")
        waitFor(app, "onboarding.lightIsYellow")
        snap("direct-02-mode-button-step")
        // Not switched yet: joining fails, so the manual Settings instructions appear.
        tap(app, "onboarding.lightIsYellow")
        waitFor(app, "onboarding.joinedIt")
        snap("direct-03-join-in-settings")
        tap(app, "onboarding.joinedIt")
        waitFor(app, "onboarding.problemTitle", timeout: 60)
        snap("direct-04-not-in-direct-mode")
        tap(app, "onboarding.tryAgain")
        waitFor(app, "onboarding.lightIsYellow")
        pressPretendButtons(app, ["sim.modeButton"])
        tap(app, "onboarding.lightIsYellow")
        waitFor(app, "onboarding.startDriving", timeout: 60)
        snap("direct-05-connected-directly")
        tap(app, "onboarding.startDriving")
        waitForMainTabs(app)
        snap("direct-06-main-tabs")
    }

    // MARK: 4. Wi-Fi setup by QR code

    func test4_QRCode() {
        let app = launch()
        goToFinding(app)
        tap(app, "onboarding.notMine")
        sleep(1)
        app.swipeUp()
        tap(app, "onboarding.choice.wifi")
        waitFor(app, "onboarding.wifiNext")
        snap("qr-01-explain")
        tap(app, "onboarding.wifiNext")
        let ssid = waitFor(app, "onboarding.ssidField")
        snap("qr-02-details-empty")
        ssid.tap()
        ssid.typeText("Smith Family")
        let password = element(app, "onboarding.passwordField")
        password.tap()
        password.typeText("short")
        tap(app, "onboarding.showCode")
        waitFor(app, "onboarding.detailsError")
        snap("qr-03-password-too-short")
        password.tap()
        password.typeText("bread42")
        snap("qr-04-password-shown")
        tap(app, "onboarding.showCode")
        waitFor(app, "onboarding.codeLightFlashing")
        snap("qr-04b-press-pair-button")
        tap(app, "onboarding.codeLightFlashing")
        waitFor(app, "onboarding.qrCode")
        snap("qr-05-code-on-screen")
        app.swipeUp()
        snap("qr-06-code-scrolled")
        pressPretendButtons(app, ["sim.pairButton", "sim.showQR"], snapName: "qr-07-pretend-panel")
        waitForMainTabs(app)
        snap("qr-08-connected")
    }

    // MARK: 5. Demo

    func test5_TryTheDemo() {
        let app = launch()
        tap(app, "onboarding.demoButton")
        waitForMainTabs(app)
        snap("demo-01-main-tabs")
    }

    // MARK: 6. Picker after relaunch: auto-connect

    func test6_PickerAutoConnects() {
        var app = launch()
        pairOverWiFi(app)
        app.terminate()
        app = launch(reset: false)
        // The banner shows for about two seconds and can be gone before the test framework
        // first looks, so it is photographed when seen; the outcome is what is asserted.
        if element(app, "picker.autoConnect").waitForExistence(timeout: 6) { snap("picker-01-auto-connecting") }
        waitForMainTabs(app)
        snap("picker-02-connected")
    }

    // MARK: 7. Forget a model

    func test7_ForgetModel() {
        var app = launch()
        pairOverWiFi(app)
        app.terminate()
        app = launch(reset: false, extra: ["-onboardingNoAutoConnect"])
        waitFor(app, "picker.card.0")
        sleep(1)
        snap("picker-03-list")
        tap(app, "picker.more.0")
        snap("picker-04-menu")
        tap(app, "picker.forget")
        // iOS 26 renders a dialog button as two nested accessibility nodes that both carry
        // the identifier, so take the first match.
        let confirm = app.buttons["picker.forgetConfirm"].firstMatch.exists
            ? app.buttons["picker.forgetConfirm"].firstMatch
            : app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Forget '")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        snap("picker-05-forget-confirm")
        confirm.tap()
        waitFor(app, "onboarding.findButton")
        snap("picker-06-after-forget-welcome")
    }

    // MARK: States the simulated model can't produce by itself

    func test8_NothingFoundAndManualAddress() {
        let app = launch(extra: ["-onboardingHideFound"])
        goToFinding(app)
        snap("nothing-01-searching")
        waitFor(app, "onboarding.choicesTitle", timeout: 20)
        snap("nothing-02-choices")
        app.swipeUp()
        snap("nothing-03-choices-scrolled")
        tap(app, "onboarding.choice.address")
        let field = waitFor(app, "onboarding.addressField")
        snap("address-01-empty")
        field.typeText("my model")
        tap(app, "onboarding.addressConnect")
        waitFor(app, "onboarding.addressError")
        snap("address-02-not-an-address")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8))
        field.typeText("192.168.1.50")
        tap(app, "onboarding.addressConnect")
        waitFor(app, "onboarding.lightIsFlashing")
        snap("address-03-found-pair-step")
    }

    func test9_PermissionDenied() {
        let app = launch(extra: ["-onboardingDenyNetwork"])
        goToFinding(app, expectLooking: false)
        waitFor(app, "onboarding.deniedTitle", timeout: 10)
        waitFor(app, "onboarding.openSettings")
        snap("denied-01-turn-on-in-settings")
    }

    func test10_PairAgainFromPicker() {
        var app = launch()
        pairOverWiFi(app)
        app.terminate()
        app = launch(reset: false, extra: ["-onboardingNeedsPairing"])
        waitFor(app, "picker.pairAgain.0")
        XCTAssertFalse(element(app, "picker.autoConnect").exists, "Must not auto-connect to a model that needs pairing")
        snap("pairagain-01-picker-needs-pairing")
        tap(app, "picker.pairAgain.0")
        waitFor(app, "onboarding.useFound")
        snap("pairagain-02-found")
        tap(app, "onboarding.useFound")
        waitFor(app, "onboarding.lightIsFlashing")
        pressPretendButtons(app, ["sim.pairButton"])
        tap(app, "onboarding.lightIsFlashing")
        waitForMainTabs(app)
    }

    func test11_Landscape() {
        let app = launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        goToFinding(app, snaps: true, prefix: "land-")
        waitFor(app, "onboarding.useFound")
        snap("land-03-found")
        tap(app, "onboarding.useFound")
        waitFor(app, "onboarding.lightIsFlashing")
        snap("land-04-pair-button-step")
        tap(app, "onboarding.back")
        tap(app, "onboarding.notMine")
        sleep(1)
        app.swipeUp()
        tap(app, "onboarding.choice.wifi")
        tap(app, "onboarding.wifiNext")
        let ssid = waitFor(app, "onboarding.ssidField")
        ssid.tap()
        ssid.typeText("Smith Family\n")
        snap("land-05-wifi-details")
        tap(app, "onboarding.showCode")
        tap(app, "onboarding.codeLightFlashing")
        waitFor(app, "onboarding.qrCode")
        snap("land-06-code-on-screen")
        for _ in 0..<3 {
            tap(app, "onboarding.back")
            sleep(1)
        }
        app.swipeUp()
        tap(app, "onboarding.choice.direct")
        waitFor(app, "onboarding.lightIsYellow")
        snap("land-07-mode-button-step")
    }
}
