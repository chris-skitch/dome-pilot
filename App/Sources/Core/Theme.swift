import SwiftUI
import DomeProtocol
import DomeSession

/// Colours, spacing and shared controls. Every screen uses these so the app reads as one thing.
enum Theme {
    static let navy = Color(red: 0.043, green: 0.122, blue: 0.294)
    static let cobalt = Color(red: 0.118, green: 0.435, blue: 0.851)
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.125)
    static let stopRed = Color(red: 0.86, green: 0.16, blue: 0.16)
    static let good = Color(red: 0.2, green: 0.72, blue: 0.4)

    /// Screen background: adapts to light and dark.
    static let background = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)

    static let corner: CGFloat = 16
    static let spacing: CGFloat = 16
    /// Minimum size for anything tappable while driving.
    static let minimumTarget: CGFloat = 56
}

/// A filled, full-width primary button.
struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.cobalt
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
            .background(tint.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// A quieter, outlined full-width button.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 16)
            .foregroundStyle(Theme.cobalt)
            .background(Theme.cobalt.opacity(configuration.isPressed ? 0.2 : 0.1),
                        in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// The stop button. Always the same shape, colour and word wherever it appears.
/// Stops driving, the dome, any built-in action and any sequence.
struct StopButton: View {
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Stop", systemImage: "octagon.fill")
                .font(compact ? .headline : .title3.bold())
                .labelStyle(.titleAndIcon)
                // Never wrap or squeeze "Stop", at any text size: neighbours give way instead.
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, compact ? 14 : 22)
                .frame(minWidth: compact ? 88 : 120, minHeight: Theme.minimumTarget)
                .foregroundStyle(.white)
                .background(Theme.stopRed, in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .layoutPriority(2)
        .accessibilityIdentifier("stopButton")
        .accessibilityLabel("Stop")
        .accessibilityHint("Stops your model straight away")
    }
}

/// Battery level with a charging mark. Shows a dash until the unit has reported.
struct BatteryBadge: View {
    let state: RobotState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(state.battery.map { "\($0)%" } ?? "–")
                .monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(isLow ? Theme.stopRed : .primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("batteryBadge")
    }

    private var isLow: Bool { (state.battery ?? 100) < 20 && state.charging != .charging }

    private var symbol: String {
        if state.charging == .charging || state.charging == .full { return "battery.100.bolt" }
        switch state.battery ?? 100 {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    private var accessibilityText: String {
        guard let level = state.battery else { return String(localized: "Battery level unknown") }
        if state.charging == .charging { return String(localized: "Battery \(level) percent, charging") }
        return String(localized: "Battery \(level) percent")
    }
}

/// A small pill that says, in plain words, whether the app is talking to the unit.
struct ConnectionPill: View {
    let state: ConnectionState

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(colour).frame(width: 9, height: 9)
            Text(text).font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connectionPill")
    }

    private var colour: Color {
        switch state {
        case .connected: Theme.good
        case .connecting, .authenticating, .reconnecting: Theme.amber
        case .idle, .unauthorized, .failed: Theme.stopRed
        }
    }

    var text: String { Self.text(for: state) }

    static func text(for state: ConnectionState) -> String {
        switch state {
        case .connected: String(localized: "Connected")
        case .connecting, .authenticating: String(localized: "Connecting…")
        case .reconnecting: String(localized: "Reconnecting…")
        case .idle: String(localized: "Not connected")
        case .unauthorized: String(localized: "Needs pairing again")
        case .failed: String(localized: "Can't connect")
        }
    }
}

extension StopReason {
    /// A sentence explaining why the unit was stopped, for a banner. Nil for a plain release.
    var explanation: String? {
        switch self {
        case .released: nil
        case .emergencyStop: String(localized: "Stopped. You can drive again when you're ready.")
        case .controllerDisconnected: String(localized: "Stopped because the controller disconnected.")
        case .appBackgrounded: String(localized: "Stopped because Dome Pilot left the screen.")
        case .connectionLost: String(localized: "Stopped because the connection dropped. Release and press again once reconnected.")
        case .videoStalled: String(localized: "Stopped because the camera picture froze.")
        case .sessionEnded: nil
        }
    }
}

extension ActionMode {
    /// The app's own wording for each built-in action.
    var title: String {
        switch self {
        case .turnAround: String(localized: "Turn around")
        case .turnLeft: String(localized: "Turn left")
        case .turnRight: String(localized: "Turn right")
        case .forward: String(localized: "Go forward")
        case .propArm: String(localized: "Prop arm")
        case .patrol: String(localized: "Patrol")
        case .dance: String(localized: "Dance")
        case .walkCircle: String(localized: "Circle")
        case .frontLED: String(localized: "Front light")
        case .backLED: String(localized: "Back light")
        case .shakeHead: String(localized: "Shake head")
        case .utilityArm: String(localized: "Utility arm")
        case .shortLCD: String(localized: "Short display")
        case .longLCD: String(localized: "Long display")
        case .projector1: String(localized: "Projector 1")
        case .projector2: String(localized: "Projector 2")
        }
    }

    /// One line on what the model does. From the kit's user guide and the first hardware test.
    var blurb: String {
        switch self {
        case .turnAround: String(localized: "Turns to face the other way.")
        case .turnLeft: String(localized: "Turns to the left.")
        case .turnRight: String(localized: "Turns to the right.")
        case .forward: String(localized: "Drives forward a short way.")
        case .propArm: String(localized: "Raises or lowers the prop arm.")
        case .patrol: String(localized: "Explores by itself, avoiding walls and steps.")
        case .dance: String(localized: "Performs a dance routine.")
        case .walkCircle: String(localized: "Drives round in a circle.")
        case .frontLED: String(localized: "Front light on or off.")
        case .backLED: String(localized: "Back light on or off.")
        case .shakeHead: String(localized: "Turns the dome from side to side.")
        case .utilityArm: String(localized: "Moves the two arms out or back in.")
        case .shortLCD: String(localized: "Light pattern on the short display, on or off.")
        case .longLCD: String(localized: "Light pattern on the long display, on or off.")
        case .projector1: String(localized: "Plays stored recording 1. Best in a dim room, aimed at a pale wall.")
        case .projector2: String(localized: "Plays stored recording 2. Best in a dim room, aimed at a pale wall.")
        }
    }

    var symbol: String {
        switch self {
        case .turnAround: "arrow.uturn.down"
        case .turnLeft: "arrow.turn.up.left"
        case .turnRight: "arrow.turn.up.right"
        case .forward: "arrow.up"
        case .propArm: "wand.and.rays"
        case .patrol: "figure.walk.motion"
        case .dance: "music.note"
        case .walkCircle: "arrow.triangle.2.circlepath"
        case .frontLED: "lightbulb"
        case .backLED: "lightbulb.fill"
        case .shakeHead: "arrow.left.arrow.right"
        case .utilityArm: "wrench.adjustable"
        case .shortLCD: "rectangle"
        case .longLCD: "rectangle.split.3x1"
        case .projector1: "videoprojector"
        case .projector2: "videoprojector.fill"
        }
    }
}

extension SoundClip {
    /// The app's own names for the unit's 19 built-in sounds.
    var title: String {
        switch id {
        case 0: String(localized: "Getting it together")
        case 1: String(localized: "Sing-song")
        case 2: String(localized: "Sudden trill")
        case 3: String(localized: "Alarm")
        case 4: String(localized: "Meltdown")
        case 5: String(localized: "Short answer")
        case 6: String(localized: "Warning")
        case 7: String(localized: "Yes!")
        case 8: String(localized: "Three happy chirps")
        case 9: String(localized: "Hello?")
        case 10: String(localized: "Humming alone")
        case 11: String(localized: "Whine")
        case 12: String(localized: "Raspberry")
        case 13: String(localized: "Three-note surprise")
        case 14: String(localized: "Whoop")
        case 15: String(localized: "Giggle")
        case 16: String(localized: "Not sure")
        case 17: String(localized: "Grumble")
        case 18: String(localized: "Upset")
        default: String(localized: "Sound \(id + 1)")
        }
    }
}

extension ControllerButton {
    var title: String {
        switch self {
        case .a: "A"
        case .b: "B"
        case .x: "X"
        case .y: "Y"
        case .leftShoulder: String(localized: "Left shoulder")
        case .rightShoulder: String(localized: "Right shoulder")
        case .leftTrigger: String(localized: "Left trigger")
        case .rightTrigger: String(localized: "Right trigger")
        case .dpadUp: String(localized: "D-pad up")
        case .dpadDown: String(localized: "D-pad down")
        case .dpadLeft: String(localized: "D-pad left")
        case .dpadRight: String(localized: "D-pad right")
        case .leftStickPress: String(localized: "Left stick press")
        case .rightStickPress: String(localized: "Right stick press")
        case .menu: String(localized: "Menu")
        case .options: String(localized: "Options")
        }
    }
}

extension ControllerAction {
    var title: String {
        switch self {
        case .emergencyStop: String(localized: "Stop")
        case .action(let raw): ActionMode(rawValue: raw)?.title ?? String(localized: "Action")
        case .nextSound: String(localized: "Next sound")
        case .sound(let id): SoundClip.all.first { $0.id == id }?.title ?? String(localized: "Sound")
        case .takePhoto: String(localized: "Take photo")
        case .toggleGentle: String(localized: "Gentle mode on/off")
        }
    }
}
