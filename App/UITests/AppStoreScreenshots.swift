import XCTest

/// Takes the App Store screenshots from the built-in demo, exactly as a new user reaches
/// it: a normal launch, then "Try the demo". No test hooks, so nothing on screen differs
/// from the shipped app.
///
/// Skipped unless asked for:
///   TEST_RUNNER_APPSTORE_SHOTS=1 xcodebuild test ... -only-testing:DomePilotUITests/AppStoreScreenshots
/// Pictures go to build/appstore/iphone or build/appstore/ipad.
final class AppStoreScreenshots: XCTestCase {
    private var app: XCUIApplication!

    @MainActor
    private func snap(_ name: String) {
        let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let dir = RepoPaths.build("appstore/\(idiom)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @MainActor
    private func tab(_ name: String) -> XCUIElement {
        app.mainTab(name)
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, maxSwipes: Int = 10) {
        var tries = 0
        while !(element.exists && element.isHittable) && tries < maxSwipes {
            app.swipeUp()
            tries += 1
        }
    }

    @MainActor
    func testTakeScreenshots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["APPSTORE_SHOTS"] == "1",
                          "set TEST_RUNNER_APPSTORE_SHOTS=1 to take the App Store screenshots")
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launch()

        // The first screen a new user sees.
        let demo = app.buttons["onboarding.demoButton"]
        XCTAssertTrue(demo.waitForExistence(timeout: 30), "welcome screen with Try the demo")
        demo.tap()

        // First-time driving tips, then the Drive screen with the camera picture.
        let next = app.buttons["drive.coach.next"]
        if next.waitForExistence(timeout: 20) {
            for _ in 0..<4 where next.exists { next.tap(); sleep(1) }
        }
        XCTAssertTrue(app.descendants(matching: .any)["drive.cameraPicture"].waitForExistence(timeout: 20))
        sleep(2)
        snap("01-drive")

        // Actions.
        tab("Actions").tap()
        let sections = app.segmentedControls["library.section"]
        XCTAssertTrue(sections.waitForExistence(timeout: 10))
        sleep(1)
        snap("02-actions")

        sections.buttons["Sounds"].tap()
        sleep(1)
        snap("03-sounds")

        sections.buttons["Sequences"].tap()
        sleep(1)
        snap("04-sequences")

        // Game controller settings.
        tab("Settings").tap()
        sleep(1)
        snap("05-settings")
        let controller = app.buttons["settings.controller"]
        scrollTo(controller)
        if controller.exists {
            controller.tap()
            sleep(2)
            snap("06-controller")
            // It is a sheet or a pushed screen depending on the device: leave it either way.
            let done = app.buttons["Done"].firstMatch
            if done.exists { done.tap() } else if app.navigationBars.buttons.firstMatch.exists {
                app.navigationBars.buttons.firstMatch.tap()
            }
            sleep(1)
        }

        // Help: the key to the lights and buttons.
        let help = app.buttons["settings.help"]
        scrollTo(help)
        XCTAssertTrue(help.exists)
        help.tap()
        sleep(2)
        snap("07-help-lights")
        app.swipeUp()
        app.swipeUp()
        sleep(1)
        snap("08-help-more")
    }
}
