import AppIntents
import DomeProtocol

// Siri and Shortcuts.
//
// By design nothing that makes your model travel across the floor can be started from
// a shortcut or by voice. The action choice below simply does not list those actions,
// and a sequence is refused if any step would move your model. Stop is always allowed.

// MARK: - Reaching the running app

@MainActor
enum IntentSupport {
    static let notConnected: LocalizedStringResource = "Open Dome Pilot and connect to your model first."

    /// The live connection, once it is up. When the app has just been opened by the
    /// shortcut, gives it a few seconds to finish connecting.
    static func connection(wait: Duration = .seconds(6)) async -> UnitConnection? {
        let clock = ContinuousClock()
        let deadline = clock.now + wait
        while true {
            if let connection = AppModel.current?.active, connection.isConnected { return connection }
            if clock.now >= deadline { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

// MARK: - Sounds

enum SoundChoice: String, AppEnum {
    case s00 = "sound_00", s01 = "sound_01", s02 = "sound_02", s03 = "sound_03", s04 = "sound_04"
    case s05 = "sound_05", s06 = "sound_06", s07 = "sound_07", s08 = "sound_08", s09 = "sound_09"
    case s10 = "sound_10", s11 = "sound_11", s12 = "sound_12", s13 = "sound_13", s14 = "sound_14"
    case s15 = "sound_15", s16 = "sound_16", s17 = "sound_17", s18 = "sound_18"

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Sound")

    static let caseDisplayRepresentations: [SoundChoice: DisplayRepresentation] = [
        .s00: "Getting it together", .s01: "Sing-song", .s02: "Sudden trill", .s03: "Alarm",
        .s04: "Meltdown", .s05: "Short answer", .s06: "Warning", .s07: "Yes!",
        .s08: "Three happy chirps", .s09: "Hello?", .s10: "Humming alone", .s11: "Whine",
        .s12: "Raspberry", .s13: "Three-note surprise", .s14: "Whoop", .s15: "Giggle",
        .s16: "Not sure", .s17: "Grumble", .s18: "Upset",
    ]

    var clip: SoundClip? { SoundClip.all.first { $0.key == rawValue } }
}

struct PlaySoundIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a sound"
    static let description = IntentDescription("Plays one of your model's sounds.")
    static let openAppWhenRun = true

    @Parameter(title: "Sound")
    var sound: SoundChoice

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$sound)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let connection = await IntentSupport.connection(), let clip = sound.clip else {
            return .result(dialog: IntentDialog(IntentSupport.notConnected))
        }
        await connection.play(clip)
        if connection.lastError != nil {
            connection.lastError = nil
            return .result(dialog: "Your model didn't answer. Try again.")
        }
        return .result(dialog: "Playing “\(clip.title)”.")
    }
}

// MARK: - Actions that stay in one place

/// Only actions that do not make your model travel. The moving ones are left out on purpose.
enum StationaryActionChoice: String, AppEnum {
    case propArm = "prop_arm"
    case utilityArm = "utility_arm"
    case shakeHead = "shake_head"
    case frontLight = "front_led"
    case backLight = "back_led"
    case shortDisplay = "short_lcd"
    case longDisplay = "long_lcd"
    case projector1 = "projector_1"
    case projector2 = "projector_2"

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Action")

    static let caseDisplayRepresentations: [StationaryActionChoice: DisplayRepresentation] = [
        .propArm: "Prop arm", .utilityArm: "Utility arm", .shakeHead: "Shake head",
        .frontLight: "Front light", .backLight: "Back light",
        .shortDisplay: "Short display", .longDisplay: "Long display",
        .projector1: "Projector 1", .projector2: "Projector 2",
    ]

    /// Looked up by its stable key, and refused again here if it were ever to move the model.
    var mode: ActionMode? {
        ActionMode.allCases.first { $0.key == rawValue && !$0.movesUnit }
    }
}

struct RunActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Run an action"
    static let description = IntentDescription("Runs an action that doesn't make your model move around, such as a light, a display or an arm.")
    static let openAppWhenRun = true

    @Parameter(title: "Action")
    var action: StationaryActionChoice

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$action)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let mode = action.mode else {
            return .result(dialog: "That action moves your model around, so it can only be started from inside Dome Pilot.")
        }
        guard let connection = await IntentSupport.connection() else {
            return .result(dialog: IntentDialog(IntentSupport.notConnected))
        }
        await connection.run(mode)
        if connection.lastError != nil {
            connection.lastError = nil
            return .result(dialog: "Your model didn't answer. Try again.")
        }
        return .result(dialog: "Done: \(mode.title).")
    }
}

// MARK: - Sequences that stay in one place

struct SequenceEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Sequence")
    static let defaultQuery = SequenceQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SequenceQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [SequenceEntity] {
        stationary().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [SequenceEntity] { stationary() }

    /// Sequences with any travelling step are never offered.
    @MainActor
    private func stationary() -> [SequenceEntity] {
        (AppModel.current?.sequences ?? [])
            .filter { !$0.movesUnit && !$0.steps.isEmpty }
            .map { SequenceEntity(id: $0.id, name: $0.name) }
    }
}

struct RunSequenceIntent: AppIntent {
    static let title: LocalizedStringResource = "Run a sequence"
    static let description = IntentDescription("Runs one of your sequences. Sequences that make your model move around are not offered.")
    static let openAppWhenRun = true

    @Parameter(title: "Sequence")
    var sequence: SequenceEntity

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$sequence)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let connection = await IntentSupport.connection(), let model = AppModel.current else {
            return .result(dialog: IntentDialog(IntentSupport.notConnected))
        }
        guard let saved = model.sequences.first(where: { $0.id == sequence.id }) else {
            return .result(dialog: "That sequence isn't in Dome Pilot any more.")
        }
        guard !saved.movesUnit else {
            return .result(dialog: "That sequence makes your model move around, so it can only be started from inside Dome Pilot.")
        }
        await connection.run(saved)
        if connection.lastError != nil {
            connection.lastError = nil
            return .result(dialog: "Your model didn't answer. Try again.")
        }
        return .result(dialog: "Running “\(saved.name)”.")
    }
}

// MARK: - Stop

struct StopModelIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop my model"
    static let description = IntentDescription("Stops your model straight away.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Stop is never refused: it goes to whatever connection exists, without waiting.
        guard let connection = AppModel.current?.active else {
            return .result(dialog: "Your model isn't connected, so there's nothing to stop.")
        }
        await connection.emergencyStop()
        return .result(dialog: "Stopped.")
    }
}

// MARK: - Battery

struct BatteryLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Check battery"
    static let description = IntentDescription("Tells you how much battery your model has left.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let connection = await IntentSupport.connection() else {
            return .result(dialog: IntentDialog(IntentSupport.notConnected))
        }
        // The level arrives a moment after connecting.
        for _ in 0..<12 where connection.robot.battery == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let level = connection.robot.battery else {
            return .result(dialog: "Your model hasn't reported its battery yet. Try again in a moment.")
        }
        let charging = connection.robot.charging == .charging ? " It's charging." : ""
        return .result(dialog: "Your model's battery is at \(level) percent.\(charging)")
    }
}

// MARK: - Phrases

struct DomePilotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlaySoundIntent(),
            phrases: [
                "Play \(\.$sound) with \(.applicationName)",
                "Make a sound with \(.applicationName)",
            ],
            shortTitle: "Play a sound", systemImageName: "speaker.wave.2")
        AppShortcut(
            intent: RunActionIntent(),
            phrases: [
                "Run \(\.$action) with \(.applicationName)",
                "Do an action with \(.applicationName)",
            ],
            shortTitle: "Run an action", systemImageName: "sparkles")
        AppShortcut(
            intent: RunSequenceIntent(),
            phrases: [
                "Run a sequence with \(.applicationName)",
                "Start a sequence in \(.applicationName)",
            ],
            shortTitle: "Run a sequence", systemImageName: "list.number")
        AppShortcut(
            intent: StopModelIntent(),
            phrases: [
                "Stop with \(.applicationName)",
                "Stop my model with \(.applicationName)",
            ],
            shortTitle: "Stop", systemImageName: "octagon.fill")
        AppShortcut(
            intent: BatteryLevelIntent(),
            phrases: [
                "Check battery in \(.applicationName)",
                "How is my model's battery in \(.applicationName)",
            ],
            shortTitle: "Check battery", systemImageName: "battery.75")
    }
}
