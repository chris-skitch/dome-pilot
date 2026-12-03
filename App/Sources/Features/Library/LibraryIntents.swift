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

    /// The name the owner gave the connected model, or nil when it has none.
    private static func ownName(_ connection: UnitConnection) -> String? {
        let name = connection.unit.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// What Siri calls the connected model mid-sentence: "Artoo", or "your model".
    static func name(of connection: UnitConnection) -> String {
        ownName(connection) ?? String(localized: "your model")
    }

    /// The same at the start of a sentence: "Artoo", or "Your model".
    static func sentenceName(of connection: UnitConnection) -> String {
        ownName(connection) ?? String(localized: "Your model")
    }

    /// "Artoo's", or "Your model's". Kept as one string so translations can reorder it.
    static func possessive(of connection: UnitConnection) -> String {
        guard let name = ownName(connection) else { return String(localized: "Your model's") }
        return String(localized: "\(name)'s")
    }

    static func noAnswer(from connection: UnitConnection) -> IntentDialog {
        IntentDialog("\(sentenceName(of: connection)) didn't answer. Try again.")
    }

    /// When a shortcut names a model that isn't the one Dome Pilot is connected to, the
    /// reply to give instead of acting. Nil when it's fine to go ahead. Choosing which
    /// model a shortcut controls is not offered yet, so nothing switches models here.
    static func mismatch(_ wanted: ModelEntity?, _ connection: UnitConnection) -> IntentDialog? {
        guard let wanted, wanted.id != connection.unit.uuid else { return nil }
        return IntentDialog("Dome Pilot is connected to \(name(of: connection)), not \(wanted.name).")
    }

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
        // Synonyms are other names Siri accepts ("Use Dome Pilot to play laugh"). Keep them
        // unlike each other's sound so Siri doesn't pick the wrong clip, and don't start
        // them with "say" or "do": Siri takes those as its own commands.
        .s00: DisplayRepresentation(title: "Getting it together", synonyms: ["warm up"]),
        .s01: DisplayRepresentation(title: "Sing-song", synonyms: ["sing", "song"]),
        .s02: DisplayRepresentation(title: "Sudden trill", synonyms: ["trill"]),
        .s03: DisplayRepresentation(title: "Alarm", synonyms: ["siren"]),
        .s04: DisplayRepresentation(title: "Meltdown", synonyms: ["freak out", "panic"]),
        .s05: DisplayRepresentation(title: "Short answer", synonyms: ["quick reply"]),
        .s06: DisplayRepresentation(title: "Warning", synonyms: ["caution"]),
        .s07: DisplayRepresentation(title: "Yes!", synonyms: ["yes", "agree"]),
        .s08: DisplayRepresentation(title: "Three happy chirps", synonyms: ["chirp", "happy chirps", "be happy"]),
        .s09: DisplayRepresentation(title: "Hello?", synonyms: ["hello", "hi"]),
        .s10: DisplayRepresentation(title: "Humming alone", synonyms: ["hum"]),
        .s11: DisplayRepresentation(title: "Whine", synonyms: ["moan"]),
        .s12: DisplayRepresentation(title: "Raspberry", synonyms: ["blow a raspberry", "rude noise"]),
        .s13: DisplayRepresentation(title: "Three-note surprise", synonyms: ["surprise", "surprised"]),
        .s14: DisplayRepresentation(title: "Whoop", synonyms: ["cheer", "celebrate"]),
        .s15: DisplayRepresentation(title: "Giggle", synonyms: ["laugh", "chuckle"]),
        .s16: DisplayRepresentation(title: "Not sure", synonyms: ["maybe", "I don't know"]),
        .s17: DisplayRepresentation(title: "Grumble", synonyms: ["grumpy", "complain"]),
        .s18: DisplayRepresentation(title: "Upset", synonyms: ["sad", "cry"]),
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
            return .result(dialog: IntentSupport.noAnswer(from: connection))
        }
        return .result(dialog: "Playing “\(clip.title)” on \(IntentSupport.name(of: connection)).")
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
        .propArm: DisplayRepresentation(title: "Prop arm", synonyms: ["the prop arm"]),
        .utilityArm: DisplayRepresentation(title: "Utility arm", synonyms: ["the utility arm", "tool arm"]),
        .shakeHead: DisplayRepresentation(title: "Shake head", synonyms: ["shake your head", "head shake"]),
        .frontLight: DisplayRepresentation(title: "Front light", synonyms: ["front lights", "flash the front light"]),
        .backLight: DisplayRepresentation(title: "Back light", synonyms: ["back lights", "rear light"]),
        .shortDisplay: DisplayRepresentation(title: "Short display", synonyms: ["short light show"]),
        .longDisplay: DisplayRepresentation(title: "Long display", synonyms: ["long light show", "light show"]),
        .projector1: DisplayRepresentation(title: "Projector 1", synonyms: ["projector one", "projector"]),
        .projector2: DisplayRepresentation(title: "Projector 2", synonyms: ["projector two"]),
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
            return .result(dialog: IntentSupport.noAnswer(from: connection))
        }
        return .result(dialog: "Done: \(mode.title) on \(IntentSupport.name(of: connection)).")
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
            return .result(dialog: IntentSupport.noAnswer(from: connection))
        }
        return .result(dialog: "Running “\(saved.name)” on \(IntentSupport.name(of: connection)).")
    }
}

// MARK: - Your models, by name

/// A model this app has paired with, so its name can be said in a phrase ("Stop Artoo with
/// Dome Pilot"). The demo model is not offered.
struct ModelEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Model")
    static let defaultQuery = ModelQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ModelQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ModelEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [ModelEntity] { all() }

    @MainActor
    private func all() -> [ModelEntity] {
        (AppModel.current?.units ?? [])
            .filter { !$0.isDemo && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { ModelEntity(id: $0.uuid, name: $0.name) }
    }
}

// MARK: - Stop

struct StopModelIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop my model"
    static let description = IntentDescription("Stops your model straight away.")
    static let openAppWhenRun = true

    @Parameter(title: "Model")
    var model: ModelEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Stop is never refused: it goes to whatever connection exists, without waiting,
        // even when the shortcut named a different model.
        guard let connection = AppModel.current?.active else {
            let who = model?.name ?? String(localized: "Your model")
            return .result(dialog: "\(who) isn't connected, so there's nothing to stop.")
        }
        await connection.emergencyStop()
        return .result(dialog: "Stopped \(IntentSupport.name(of: connection)).")
    }
}

// MARK: - Battery

struct BatteryLevelIntent: AppIntent {
    static let title: LocalizedStringResource = "Check battery"
    static let description = IntentDescription("Tells you how much battery your model has left.")
    static let openAppWhenRun = true

    @Parameter(title: "Model")
    var model: ModelEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let connection = await IntentSupport.connection() else {
            return .result(dialog: IntentDialog(IntentSupport.notConnected))
        }
        if let mismatch = IntentSupport.mismatch(model, connection) {
            return .result(dialog: mismatch)
        }
        // The level arrives a moment after connecting.
        for _ in 0..<12 where connection.robot.battery == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let level = connection.robot.battery else {
            return .result(dialog: "\(IntentSupport.sentenceName(of: connection)) hasn't reported its battery yet. Try again in a moment.")
        }
        let whose = IntentSupport.possessive(of: connection)
        if connection.robot.charging == .charging {
            return .result(dialog: "\(whose) battery is at \(level) percent. It's charging.")
        }
        return .result(dialog: "\(whose) battery is at \(level) percent.")
    }
}

// MARK: - Phrases

struct DomePilotShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlaySoundIntent(),
            phrases: [
                "Play \(\.$sound) with \(.applicationName)",
                "Play \(\.$sound) on \(.applicationName)",
                "Tell \(.applicationName) to play \(\.$sound)",
                "Use \(.applicationName) to play \(\.$sound)",
                "Make a sound with \(.applicationName)",
            ],
            shortTitle: "Play a sound", systemImageName: "speaker.wave.2")
        AppShortcut(
            intent: RunActionIntent(),
            phrases: [
                "Run \(\.$action) with \(.applicationName)",
                "Tell \(.applicationName) to \(\.$action)",
                "Use \(.applicationName) to \(\.$action)",
                "Do an action with \(.applicationName)",
            ],
            shortTitle: "Run an action", systemImageName: "sparkles")
        AppShortcut(
            intent: RunSequenceIntent(),
            phrases: [
                "Run a sequence with \(.applicationName)",
                "Start a sequence in \(.applicationName)",
                "Tell \(.applicationName) to run a sequence",
            ],
            shortTitle: "Run a sequence", systemImageName: "list.number")
        AppShortcut(
            intent: StopModelIntent(),
            phrases: [
                "Stop with \(.applicationName)",
                "Stop my model with \(.applicationName)",
                "Stop \(\.$model) with \(.applicationName)",
                "Tell \(.applicationName) to stop",
                "Tell \(.applicationName) to stop \(\.$model)",
            ],
            shortTitle: "Stop", systemImageName: "octagon.fill")
        AppShortcut(
            intent: BatteryLevelIntent(),
            phrases: [
                "Check battery in \(.applicationName)",
                "How is my model's battery in \(.applicationName)",
                "What's my model's battery in \(.applicationName)",
                "Check the battery on \(\.$model) in \(.applicationName)",
                "How much battery does \(\.$model) have in \(.applicationName)",
                "Check \(\.$model)'s battery in \(.applicationName)",
            ],
            shortTitle: "Check battery", systemImageName: "battery.75")
    }
}
