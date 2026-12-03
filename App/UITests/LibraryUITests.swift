import XCTest

/// Walks the Actions tab (actions, sounds, sequences) and the Settings tab against the
/// built-in simulated model, saving a picture of every distinct state.
final class LibraryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    @MainActor
    private func launch(extra: [String] = []) {
        app = XCUIApplication()
        app.launchArguments = ["-simulated", "-resetState", "-skipOnboarding"] + extra
        app.launch()
        if !app.waitForMainTab("Actions", timeout: 20) { dump("launch") }
        XCTAssertTrue(tabButton("Actions").exists, "main tabs never appeared")
    }

    /// On iPhone the tabs are in a tab bar; on iPad they can sit in a bar at the top.
    @MainActor
    private func tabButton(_ name: String) -> XCUIElement {
        app.mainTab(name)
    }

    @MainActor
    private func snap(_ name: String) {
        let dir = RepoPaths.build("screens/library")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @MainActor
    private func dump(_ name: String) {
        let url = URL(fileURLWithPath: "/private/tmp/claude-501/-Users-cs-ClaudeCode-r2d2/ded4467d-9a20-40a5-a110-ee4a777a3302/scratchpad/dump-\(name).txt")
        try? app.debugDescription.write(to: url, atomically: true, encoding: .utf8)
    }

    @MainActor
    private func openActionsTab(_ section: String = "Actions") {
        tabButton("Actions").tap()
        let control = app.segmentedControls["library.section"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.buttons[section].tap()
    }

    @MainActor
    private func openSettingsTab() {
        tabButton("Settings").tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func stop() {
        app.buttons["stopButton"].firstMatch.tap()
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in container: XCUIElement? = nil, maxSwipes: Int = 8) {
        let list = container ?? app.scrollViews.firstMatch
        var tries = 0
        while !(element.exists && element.isHittable) && tries < maxSwipes {
            list.swipeUp()
            tries += 1
        }
    }

    /// Flips a switch by tapping its right-hand end, where the control is.
    @MainActor
    private func flip(_ toggle: XCUIElement) {
        toggle.flipSwitch()
    }

    @MainActor
    private func replaceText(in field: XCUIElement, with text: String) {
        field.tap()
        let current = (field.value as? String) ?? ""
        if !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        }
        field.typeText(text)
    }

    // MARK: Actions

    @MainActor
    func testActionsTab() {
        launch()
        openActionsTab()
        scrollTo(app.buttons["action.shake_head"])
        XCTAssertTrue(app.buttons["action.shake_head"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stopButton"].exists, "Stop must be in the navigation bar")
        snap("01-actions")

        // A non-travelling action runs straight away.
        app.buttons["action.shake_head"].tap()
        expectation(for: NSPredicate(format: "value == 'Sent'"), evaluatedWith: app.buttons["action.shake_head"])
        waitForExpectations(timeout: 3)
        snap("02-actions-sent")

        // A travelling action asks first, then runs, then Stop ends it.
        scrollTo(app.buttons["action.dance"])
        app.buttons["action.dance"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "no confirmation before a travelling action")
        XCTAssertTrue(alert.staticTexts["Is the floor clear?"].exists)
        snap("03-actions-confirm-travel")
        alert.buttons["Go ahead"].firstMatch.tap()
        let banner = app.otherElements["running.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "running banner missing")
        XCTAssertTrue(app.staticTexts["Dance is running"].exists)
        snap("04-actions-running")
        stop()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: banner)
        waitForExpectations(timeout: 5)
        snap("05-actions-stopped")

        // Second time in the same session: no question outside gentle mode.
        scrollTo(app.buttons["action.turn_left"])
        app.buttons["action.turn_left"].tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "should only ask the first time")
        stop()
        expectation(for: gone, evaluatedWith: banner)
        waitForExpectations(timeout: 5)

        // Gentle mode asks every time.
        openSettingsTab()
        let gentle = app.switches["settings.gentle"]
        scrollTo(gentle, in: app.collectionViews.firstMatch)
        flip(gentle)
        openActionsTab()
        scrollTo(app.buttons["action.turn_right"])
        app.buttons["action.turn_right"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3), "gentle mode must always ask")
        snap("06-actions-confirm-gentle")
        app.alerts.firstMatch.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(banner.exists, "cancelling must not move the model")
    }

    // MARK: Sounds

    @MainActor
    func testSounds() {
        launch()
        openActionsTab("Sounds")
        let hello = app.buttons["sound.play.9"]
        XCTAssertTrue(hello.waitForExistence(timeout: 5))
        snap("10-sounds")

        hello.tap()
        XCTAssertTrue(app.staticTexts["Playing…"].waitForExistence(timeout: 3))
        snap("11-sounds-playing")

        // Favourite one: it moves to a "Favourites" group at the top.
        let star = app.buttons["sound.favourite.7"]
        star.tap()
        XCTAssertTrue(app.staticTexts["Favourites"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["sound.favourite.7"].label, "Remove Yes! from favourites")
        snap("12-sounds-favourite")

        // Search.
        let search = app.textFields["sounds.search"]
        search.tap()
        search.typeText("hel")
        XCTAssertTrue(app.buttons["sound.play.9"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["sound.play.3"].exists, "Alarm should be filtered out")
        snap("13-sounds-search")
        app.buttons["sounds.clearSearch"].tap()
        search.tap()
        search.typeText("zzzz")
        XCTAssertTrue(app.staticTexts["No sounds found"].waitForExistence(timeout: 3))
        snap("14-sounds-no-match")
    }

    @MainActor
    func testMutedSoundsShowUnmute() {
        launch()
        openSettingsTab()
        let mute = app.switches["settings.mute"]
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        scrollTo(mute, in: app.collectionViews.firstMatch)
        flip(mute)
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: mute)
        waitForExpectations(timeout: 8)

        openActionsTab("Sounds")
        XCTAssertTrue(app.otherElements["sounds.mutedNotice"].waitForExistence(timeout: 5)
                      || app.buttons["sounds.unmute"].waitForExistence(timeout: 5))
        snap("15-sounds-muted")
        app.buttons["sounds.unmute"].tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["sounds.unmute"])
        waitForExpectations(timeout: 8)
        snap("16-sounds-unmuted")
    }

    // MARK: Sequences

    @MainActor
    func testSequenceLifecycle() {
        launch()
        openActionsTab("Sequences")

        // First time: starters are offered, nothing travels.
        XCTAssertTrue(app.otherElements["sequences.empty"].waitForExistence(timeout: 5)
                      || app.buttons["sequences.starter.greeting"].waitForExistence(timeout: 5))
        snap("20-sequences-empty")

        // Build a three-step sequence.
        app.buttons["sequences.new"].tap()
        let name = app.textFields["sequenceEditor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(in: name, with: "Hello trio")
        app.pressReturn()
        snap("21-editor-empty")

        app.buttons["sequenceEditor.addStep"].tap()
        XCTAssertTrue(app.buttons["stepPicker.done"].waitForExistence(timeout: 5))
        snap("22-step-picker-actions")
        // The list is lazy and the sheet is short on iPad: scroll to the row first.
        scrollTo(app.buttons["stepPicker.action.front_led"], in: app.collectionViews["stepPicker.list"])
        app.buttons["stepPicker.action.front_led"].tap()
        app.segmentedControls["stepPicker.kind"].buttons["Sounds"].tap()
        // The list is lazy: on a smaller screen the tenth sound is not built until scrolled to.
        scrollTo(app.buttons["stepPicker.sound.9"], in: app.collectionViews["stepPicker.list"])
        app.buttons["stepPicker.sound.9"].tap()
        snap("23-step-picker-sounds")
        app.segmentedControls["stepPicker.kind"].buttons["Actions"].tap()
        scrollTo(app.buttons["stepPicker.action.shake_head"], in: app.collectionViews["stepPicker.list"])
        app.buttons["stepPicker.action.shake_head"].tap()
        app.buttons["stepPicker.done"].tap()

        XCTAssertTrue(app.staticTexts["Shake head"].firstMatch.waitForExistence(timeout: 5))
        snap("24-editor-three-steps")

        // Reorder: the shake-head step is third; move it up with the step's menu.
        let third = app.staticTexts["Shake head"].firstMatch
        third.press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Move up"].waitForExistence(timeout: 3))
        snap("25-editor-step-menu")
        app.buttons["Move up"].tap()
        // Shake head now sits above the sound.
        let shake = app.staticTexts["Shake head"].firstMatch
        let hello = app.staticTexts["Hello?"].firstMatch
        XCTAssertTrue(shake.waitForExistence(timeout: 3) && hello.waitForExistence(timeout: 3))
        XCTAssertLessThan(shake.frame.minY, hello.frame.minY, "step did not move up")

        // Reorder mode (drag handles) and wait time.
        app.buttons["sequenceEditor.reorder"].tap()
        snap("26-editor-reorder-mode")
        app.buttons["sequenceEditor.reorder"].tap()

        // Try it: a stationary sequence runs without a question.
        app.buttons["sequenceEditor.try"].tap()
        XCTAssertTrue(app.otherElements["running.banner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Step '")).firstMatch.waitForExistence(timeout: 5))
        snap("27-editor-trying")
        stop()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.otherElements["running.banner"])
        waitForExpectations(timeout: 5)

        app.buttons["sequenceEditor.save"].tap()
        XCTAssertTrue(app.buttons["sequence.run.Hello trio"].waitForExistence(timeout: 5))
        snap("28-sequences-list")

        // Run it from the list and watch the progress.
        app.buttons["sequence.run.Hello trio"].tap()
        let progress = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Step ' AND label CONTAINS ' of 3'")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 6), "no live progress")
        snap("29-sequence-running")
        stop()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: progress)
        waitForExpectations(timeout: 5)

        // Duplicate, then delete the copy.
        app.buttons["sequence.more.Hello trio"].tap()
        app.buttons["Duplicate"].tap()
        XCTAssertTrue(app.buttons["sequence.run.Hello trio copy"].waitForExistence(timeout: 5))
        snap("30-sequences-duplicated")
        app.buttons["sequence.more.Hello trio copy"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["sequences.confirmDelete"].waitForExistence(timeout: 3))
        snap("31-sequences-confirm-delete")
        app.buttons["sequences.confirmDelete"].firstMatch.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["sequence.run.Hello trio copy"])
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.buttons["sequence.run.Hello trio"].exists)
    }

    @MainActor
    func testTravellingSequenceAsksFirst() {
        launch()
        openActionsTab("Sequences")
        app.buttons["sequences.new"].tap()
        let name = app.textFields["sequenceEditor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(in: name, with: "Spin")
        app.pressReturn()
        app.buttons["sequenceEditor.addStep"].tap()
        app.buttons["stepPicker.action.turn_left"].tap()
        app.buttons["stepPicker.done"].tap()
        flip(app.switches["sequenceEditor.loops"])
        snap("32-editor-travelling-repeat")
        app.buttons["sequenceEditor.save"].tap()
        XCTAssertTrue(app.buttons["sequence.run.Spin"].waitForExistence(timeout: 5))
        snap("33-sequences-moves-tag")
        app.buttons["sequence.run.Spin"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        app.alerts.firstMatch.buttons["Go ahead"].firstMatch.tap()
        XCTAssertTrue(app.otherElements["running.banner"].waitForExistence(timeout: 5))
        stop()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.otherElements["running.banner"])
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testAddStarterSequence() {
        launch()
        openActionsTab("Sequences")
        let add = app.buttons["sequences.starter.greeting"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.buttons["sequence.run.Say hello"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["sequences.starter.greeting"].exists)
    }

    // MARK: Settings

    @MainActor
    func testSettings() {
        launch()
        openSettingsTab()
        XCTAssertTrue(app.buttons["stopButton"].exists)
        // The game controller row sits right under the model section.
        XCTAssertTrue(app.buttons["settings.controller"].waitForExistence(timeout: 5))
        snap("40-settings-top")
        scrollTo(app.switches["settings.mute"], in: app.collectionViews.firstMatch)
        XCTAssertTrue(app.switches["settings.mute"].waitForExistence(timeout: 5))

        // The toggles live on the model: they show progress, then hold the new value.
        let face = app.switches["settings.faceDetection"]
        scrollTo(face, in: app.collectionViews.firstMatch)
        let before = face.value as? String
        flip(face)
        expectation(for: NSPredicate(format: "value != %@", before ?? ""), evaluatedWith: face)
        waitForExpectations(timeout: 8)
        snap("41-settings-toggled")

        let gentle = app.switches["settings.gentle"]
        scrollTo(gentle, in: app.collectionViews.firstMatch)
        snap("42-settings-driving")
        let gentleBefore = gentle.value as? String
        flip(gentle)
        XCTAssertNotEqual(gentle.value as? String, gentleBefore)

        // Further down: controller, switch, help, about.
        scrollTo(app.buttons["settings.about"], in: app.collectionViews.firstMatch)
        snap("43-settings-bottom")
    }

    @MainActor
    func testRename() {
        launch()
        openSettingsTab()
        app.buttons["settings.name"].tap()
        let field = app.textFields["rename.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        snap("44-rename")
        replaceText(in: field, with: "Pilot Pete")
        app.pressReturn()
        // The keyboard's Done key saves, the same as the Save name button.
        // (The screen is already closing, so only press Save if it is still there shortly after.)
        if !app.buttons["settings.name"].waitForExistence(timeout: 4), app.buttons["Save name"].isHittable {
            app.buttons["Save name"].tap()
        }
        XCTAssertTrue(app.buttons["settings.name"].waitForExistence(timeout: 8))
        snap("45-renamed")
        XCTAssertTrue(app.buttons["settings.name"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.name"].label.contains("Pilot Pete"), "new name not shown")
        snap("45-renamed")

        // Too long: the field stops at 16 letters.
        app.buttons["settings.name"].tap()
        let again = app.textFields["rename.field"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        replaceText(in: again, with: "A name that is far too long")
        XCTAssertEqual((again.value as? String)?.count, 16)
        snap("46-rename-limit")
    }

    @MainActor
    func testDevicesList() {
        launch()
        openSettingsTab()
        let link = app.buttons["settings.devices"]
        scrollTo(link, in: app.collectionViews.firstMatch)
        link.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'This i'")).firstMatch.waitForExistence(timeout: 8),
                      "this device should be marked")
        snap("47-devices")
        app.buttons["devices.remove.this"].tap()
        XCTAssertTrue(app.buttons["devices.confirmRemove"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'pair again'")).firstMatch.exists,
                      "stronger warning for this device")
        snap("48-devices-remove-this")
        // The question is a centred alert with its own way out.
        app.buttons["Keep it"].firstMatch.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["devices.confirmRemove"].exists)
    }

    @MainActor
    func testDiagnosticsHelpAbout() {
        launch()
        openSettingsTab()
        let help = app.buttons["settings.help"]
        scrollTo(help, in: app.collectionViews.firstMatch)
        help.tap()
        XCTAssertTrue(app.staticTexts["What the lights mean"].waitForExistence(timeout: 5))
        snap("49-help")
        app.navigationBars.buttons.firstMatch.tap()

        let diagnostics = app.buttons["settings.diagnostics"]
        scrollTo(diagnostics, in: app.collectionViews.firstMatch)
        diagnostics.tap()
        XCTAssertTrue(app.staticTexts["diagnostics.line"].firstMatch.waitForExistence(timeout: 8)
                      || app.otherElements["diagnostics.line"].firstMatch.waitForExistence(timeout: 2),
                      "diagnostics shows no log lines")
        snap("50-diagnostics")
        app.buttons["diagnostics.pause"].tap()
        XCTAssertTrue(app.buttons["Resume"].exists)
        snap("51-diagnostics-paused")
        app.buttons["Resume"].tap()
        app.navigationBars.buttons.firstMatch.tap()

        let about = app.buttons["settings.about"]
        scrollTo(about, in: app.collectionViews.firstMatch)
        about.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'independent app'")).firstMatch.waitForExistence(timeout: 5))
        snap("52-about")
        // The source code link and the licence line sit at the bottom.
        let source = app.descendants(matching: .any)["about.sourceCode"].firstMatch
        scrollTo(source, in: app.collectionViews.firstMatch)
        XCTAssertTrue(source.exists, "no source code link")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'MIT licence'")).firstMatch.exists,
                      "no licence line")
        snap("52b-about-bottom")
    }

    @MainActor
    func testSwitchModelLeavesTheTabs() {
        launch()
        openSettingsTab()
        let button = app.buttons["settings.switchModel"]
        scrollTo(button, in: app.collectionViews.firstMatch)
        button.tap()
        let gone = Date().addingTimeInterval(10)
        while app.mainTab("Drive").exists && Date() < gone { usleep(300_000) }
        XCTAssertFalse(app.mainTab("Drive").exists, "the tabs should go away")
        snap("53-after-switch-model")
    }

    // MARK: Looks

    @MainActor
    func testLandscape() {
        launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        openActionsTab()
        snap("60-landscape-actions")
        openActionsTab("Sounds")
        snap("61-landscape-sounds")
        openActionsTab("Sequences")
        snap("62-landscape-sequences")
        openSettingsTab()
        snap("63-landscape-settings")
    }

    @MainActor
    func testDarkMode() {
        launch()
        openActionsTab()
        snap("70-dark-actions")
        openActionsTab("Sounds")
        snap("71-dark-sounds")
        openActionsTab("Sequences")
        snap("72-dark-sequences")
        openSettingsTab()
        snap("73-dark-settings")
    }

    @MainActor
    func testLargeText() {
        launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        openActionsTab()
        snap("80-large-actions")
        openActionsTab("Sounds")
        snap("81-large-sounds")
        openActionsTab("Sequences")
        snap("82-large-sequences")
        openSettingsTab()
        snap("83-large-settings")
    }
}
