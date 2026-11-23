import Foundation
import DomeProtocol

// Plain value types for game controller input. None of this needs a physical controller,
// so it can be unit-tested directly.

/// Stick values → drive and dome values.
enum ControllerStickMath {
    /// Small radial deadzone so a stick that does not quite centre never creeps the model.
    static let deadzone = 0.12

    /// Applies a radial deadzone and rescales so motion starts smoothly at its edge.
    /// Input and output: x right, y forward (GameController's y is already up-positive).
    static func drive(x: Double, y: Double, deadzone: Double = deadzone) -> (x: Double, y: Double) {
        let magnitude = (x * x + y * y).squareRoot()
        guard magnitude > deadzone, magnitude.isFinite else { return (0, 0) }
        let clamped = min(1, magnitude)
        let scaled = (clamped - deadzone) / (1 - deadzone)
        let factor = scaled / magnitude
        return (x * factor, y * factor)
    }

    /// Right stick x → -1, 0 or 1 for the dome.
    static func dome(x: Double) -> Int {
        DriveMath.headDirection(x: x)
    }
}

/// Acts on press, not release, and once per press: holding a button never repeats.
struct ControllerPressFilter {
    private(set) var held: Set<ControllerButton> = []

    /// Returns true when this change is a new press that should run the button's action.
    mutating func update(_ button: ControllerButton, pressed: Bool) -> Bool {
        if pressed {
            return held.insert(button).inserted
        }
        held.remove(button)
        return false
    }

    mutating func reset() {
        held.removeAll()
    }
}

/// Remembers whether a stick was holding the model, and ignores a stick that is still held
/// after a stop until it has been let go (PROTOCOL.md safety rule 3).
struct ControllerStickLatch {
    private(set) var holding = false
    private(set) var latched = false

    enum Output: Equatable {
        case none
        case send
        case release
    }

    /// One stick event. `live`: the model is connected and the stick may drive it (not while
    /// the remap sheet is open). While not live nothing is sent, and a stick that is pushed is
    /// latched, so it must be re-centred before it drives after the connection comes up
    /// (safety rule 3). `.release` means "tell the connection this stick let go".
    mutating func event(active: Bool, live: Bool) -> Output {
        if live { return update(active: active) }
        let was = holding
        holding = false
        if active {
            latched = true
            return was ? .release : .none
        }
        let wasLatched = latched
        latched = false
        return was || wasLatched ? .release : .none
    }

    /// `active`: the processed value is outside the deadzone.
    /// A latched stick that comes back to the centre reports `.release` once, so the
    /// connection knows this source has let go.
    mutating func update(active: Bool) -> Output {
        if latched {
            if active { return .none }
            latched = false
            return .release
        }
        if active {
            holding = true
            return .send
        }
        if holding {
            holding = false
            return .release
        }
        return .none
    }

    /// Control was taken away. Returns whether the stick was holding. A stick at rest is not
    /// latched: its next push is a fresh press.
    @discardableResult
    mutating func stop() -> Bool {
        let was = holding
        if holding { latched = true }
        holding = false
        return was
    }
}

/// Editing the button → action map. A button has one action; Stop always keeps a button.
enum ControllerBindingEditor {
    enum Refusal: Equatable {
        /// The button chosen is the only one left for Stop.
        case lastStopButton(ControllerButton)
    }

    struct Result: Equatable {
        var bindings: ControllerBindings
        /// The action that lost its button because of this change, if any.
        var displaced: ControllerAction?
        var refusal: Refusal?
    }

    static func buttons(for action: ControllerAction, in bindings: ControllerBindings) -> [ControllerButton] {
        ControllerButton.allCases.filter { bindings[$0] == action }
    }

    /// Gives `action` the button `button`, replacing any button the action had before.
    /// The action the button used to do (if different) is reported as displaced.
    static func assign(_ action: ControllerAction, to button: ControllerButton,
                       in bindings: ControllerBindings) -> Result {
        var result = bindings
        let previous = bindings[button]
        if previous == action, buttons(for: action, in: bindings) == [button] {
            return Result(bindings: bindings)
        }
        if previous == .emergencyStop, action != .emergencyStop,
           buttons(for: .emergencyStop, in: bindings) == [button] {
            return Result(bindings: bindings, refusal: .lastStopButton(button))
        }
        for other in buttons(for: action, in: bindings) { result[other] = nil }
        result[button] = action
        let displaced = (previous != nil && previous != action) ? previous : nil
        return Result(bindings: result, displaced: displaced)
    }

    /// Takes every button away from `action`. Refused for Stop.
    static func clear(_ action: ControllerAction, in bindings: ControllerBindings) -> Result {
        let current = buttons(for: action, in: bindings)
        if action == .emergencyStop, let first = current.first {
            return Result(bindings: bindings, refusal: .lastStopButton(first))
        }
        var result = bindings
        for button in current { result[button] = nil }
        return Result(bindings: result)
    }
}

/// The actions offered in the remap list, and a stable key for each.
enum ControllerCatalogue {
    static let essentials: [ControllerAction] = [.emergencyStop, .nextSound, .takePhoto, .toggleGentle]
    static let actions: [ControllerAction] = ActionMode.allCases.map { .action($0.rawValue) }

    static func key(_ action: ControllerAction) -> String {
        switch action {
        case .emergencyStop: "stop"
        case .action(let raw): "action.\(raw)"
        case .nextSound: "nextSound"
        case .sound(let id): "sound.\(id)"
        case .takePhoto: "photo"
        case .toggleGentle: "gentle"
        }
    }

    /// Sounds that currently have a button, in sound order.
    static func boundSounds(in bindings: ControllerBindings) -> [ControllerAction] {
        SoundClip.all.map { ControllerAction.sound($0.id) }.filter { action in
            bindings.map.values.contains(action)
        }
    }

    /// Whether running this action from a controller needs the on-screen "clear floor" question.
    static func travels(_ action: ControllerAction) -> ActionMode? {
        guard case .action(let raw) = action, let mode = ActionMode(rawValue: raw), mode.movesUnit else { return nil }
        return mode
    }
}

extension ControllerAction {
    /// Stable key for lists and accessibility identifiers.
    var driveCatalogueKey: String { ControllerCatalogue.key(self) }
}
