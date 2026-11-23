import Foundation

/// The unit's built-in action modes, triggered with `RobotCommand.mode(id)`.
/// Display names live in the app's string catalogue, keyed by `key`.
public enum ActionMode: Int, Sendable, CaseIterable, Codable, Identifiable {
    case turnAround = 2
    case turnLeft = 3
    case turnRight = 4
    case forward = 5
    case propArm = 6
    case patrol = 9
    case dance = 10
    case walkCircle = 12
    case frontLED = 13
    case backLED = 14
    case shakeHead = 15
    case utilityArm = 16
    case shortLCD = 17
    case longLCD = 18
    case projector1 = 19
    case projector2 = 20

    public var id: Int { rawValue }

    /// Stable identifier for localisation and persistence.
    public var key: String {
        switch self {
        case .turnAround: "turn_around"
        case .turnLeft: "turn_left"
        case .turnRight: "turn_right"
        case .forward: "forward"
        case .propArm: "prop_arm"
        case .patrol: "patrol"
        case .dance: "dance"
        case .walkCircle: "walk_circle"
        case .frontLED: "front_led"
        case .backLED: "back_led"
        case .shakeHead: "shake_head"
        case .utilityArm: "utility_arm"
        case .shortLCD: "short_lcd"
        case .longLCD: "long_lcd"
        case .projector1: "projector_1"
        case .projector2: "projector_2"
        }
    }

    /// Whether the mode makes the unit travel across the floor. Used for safety prompts
    /// and to keep travelling modes out of unattended sequences by default.
    public var movesUnit: Bool {
        switch self {
        case .turnAround, .turnLeft, .turnRight, .forward, .patrol, .dance, .walkCircle: true
        default: false
        }
    }

    /// How long the action takes. Used as the default step time in sequences.
    public var defaultDuration: Duration {
        let seconds: Int = switch self {
        case .turnAround: 4
        case .turnLeft, .turnRight: 3
        case .forward: 4
        case .propArm, .utilityArm: 2
        case .patrol: 30
        case .dance: 23
        case .walkCircle: 11
        case .frontLED, .backLED, .shortLCD, .longLCD: 1
        case .shakeHead: 5
        case .projector1: 11
        case .projector2: 10
        }
        return .seconds(seconds)
    }
}

/// One step of a custom sequence: a built-in action or a sound, then a wait.
public struct SequenceStep: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable { case mode, sound }
    public var id: UUID
    public var kind: Kind
    /// An `ActionMode` raw value or a `SoundClip` id.
    public var value: Int
    /// Seconds to wait after sending before the next step. Never shorter than `minimumSeconds`.
    public var seconds: Double

    public init(id: UUID = UUID(), kind: Kind, value: Int, seconds: Double? = nil) {
        self.id = id
        self.kind = kind
        self.value = value
        self.seconds = seconds ?? 0
        self.seconds = max(self.seconds, minimumSeconds)
    }

    /// The time the action or sound itself takes; a step cannot be shorter.
    public var minimumSeconds: Double {
        switch kind {
        case .mode: Double(ActionMode(rawValue: value)?.defaultDuration.components.seconds ?? 1)
        case .sound: Double(SoundClip.all.first { $0.id == value }?.seconds ?? 2)
        }
    }

    public var effectiveSeconds: Double { max(seconds, minimumSeconds) }

    public var command: RobotCommand {
        switch kind {
        case .mode: .mode(value)
        case .sound: .playSound(id: value, interrupt: true)
        }
    }

    public var movesUnit: Bool { kind == .mode && (ActionMode(rawValue: value)?.movesUnit ?? false) }
}

/// One of the unit's 19 built-in sound clips, played with `RobotCommand.playSound`.
public struct SoundClip: Sendable, Equatable, Identifiable, Codable {
    public let id: Int
    /// Stable identifier for localisation and persistence. Display names are the app's own wording.
    public let key: String
    /// Clip length in whole seconds.
    public let seconds: Int

    public static let all: [SoundClip] = [
        SoundClip(id: 0, key: "sound_00", seconds: 4), SoundClip(id: 1, key: "sound_01", seconds: 2),
        SoundClip(id: 2, key: "sound_02", seconds: 1), SoundClip(id: 3, key: "sound_03", seconds: 1),
        SoundClip(id: 4, key: "sound_04", seconds: 4), SoundClip(id: 5, key: "sound_05", seconds: 3),
        SoundClip(id: 6, key: "sound_06", seconds: 3), SoundClip(id: 7, key: "sound_07", seconds: 2),
        SoundClip(id: 8, key: "sound_08", seconds: 2), SoundClip(id: 9, key: "sound_09", seconds: 2),
        SoundClip(id: 10, key: "sound_10", seconds: 4), SoundClip(id: 11, key: "sound_11", seconds: 2),
        SoundClip(id: 12, key: "sound_12", seconds: 1), SoundClip(id: 13, key: "sound_13", seconds: 2),
        SoundClip(id: 14, key: "sound_14", seconds: 3), SoundClip(id: 15, key: "sound_15", seconds: 2),
        SoundClip(id: 16, key: "sound_16", seconds: 3), SoundClip(id: 17, key: "sound_17", seconds: 2),
        SoundClip(id: 18, key: "sound_18", seconds: 2),
    ]
}

/// Converts a stick position to a `move` command.
public enum DriveMath {
    /// - Parameters:
    ///   - x: -1 (left) ... 1 (right)
    ///   - y: -1 (back) ... 1 (forward). Note: forward is positive here.
    ///   - speedLimit: 0...1 multiplier applied to power.
    /// - Returns: nil inside the deadzone (meaning: send a stop, then nothing).
    public static func move(x: Double, y: Double, deadzone: Double = 0.15, speedLimit: Double = 1.0) -> RobotCommand? {
        let magnitude = min(1.0, (x * x + y * y).squareRoot())
        guard magnitude >= deadzone else { return nil }
        let angle = Int((atan2(x, y) * 180 / .pi).rounded())
        let power = Int((magnitude * 100 * min(1, max(0, speedLimit))).rounded())
        guard power > 0 else { return nil }
        return .move(power: power, angle: angle)
    }

    /// Converts a horizontal stick value to a dome direction: -1, 0 or 1.
    public static func headDirection(x: Double, deadzone: Double = 0.3) -> Int {
        if x < -deadzone { return -1 }
        if x > deadzone { return 1 }
        return 0
    }
}
