import XCTest

extension XCUIApplication {
    /// One of the three main tabs. On iPhone they are in a tab bar at the bottom; on iPad
    /// they sit in a bar at the top that is not a tab bar to the test framework.
    @MainActor
    func mainTab(_ name: String) -> XCUIElement {
        let inBar = tabBars.buttons[name]
        if inBar.exists { return inBar }
        let symbols = ["gamecontroller", "gamecontroller.fill", "sparkles", "sparkle", "gearshape", "gearshape.fill"]
        let bySymbol = buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@", name, symbols)).firstMatch
        if bySymbol.exists { return bySymbol }
        return inBar
    }

    /// Waits for a main tab on either kind of device.
    @MainActor
    func waitForMainTab(_ name: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if mainTab(name).exists { return true }
            usleep(300_000)
        }
        return mainTab(name).exists
    }

    /// The keyboard's return key (Done, Next). The key itself cannot always be tapped on iPad.
    @MainActor
    func pressReturn() {
        typeText("\n")
    }
}

extension XCUIElement {
    /// Flips a switch row. The switch sits at the trailing edge whatever the row's width.
    @MainActor
    func flipSwitch() {
        coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -46, dy: 0)).tap()
    }
}
