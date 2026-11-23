import Foundation
import DomeProtocol

/// A unit this app has paired with.
struct SavedUnit: Codable, Identifiable, Equatable, Hashable {
    var uuid: String
    var name: String
    var lastHost: String
    var lastConnected: Date?
    var isDemo: Bool = false

    var id: String { uuid }
}

/// A named custom sequence of actions and sounds.
struct SavedSequence: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var steps: [SequenceStep] = []
    var loops = false

    /// True when any step makes the unit travel across the floor.
    var movesUnit: Bool { steps.contains { $0.movesUnit } }
    var totalSeconds: Double { steps.reduce(0) { $0 + $1.effectiveSeconds } }
}

/// What a game controller button can do.
enum ControllerAction: Codable, Equatable, Hashable {
    case emergencyStop
    case action(Int)          // ActionMode raw value
    case nextSound            // plays the next favourite (or next of all) sound
    case sound(Int)           // SoundClip id
    case takePhoto
    case toggleGentle
}

/// Buttons of an extended gamepad, in the framework's own terms, so any controller
/// iOS recognises maps onto them.
enum ControllerButton: String, Codable, CaseIterable, Identifiable {
    case a, b, x, y
    case leftShoulder, rightShoulder, leftTrigger, rightTrigger
    case dpadUp, dpadDown, dpadLeft, dpadRight
    case leftStickPress, rightStickPress
    case menu, options

    var id: String { rawValue }
}

struct ControllerBindings: Codable, Equatable {
    var map: [String: ControllerAction]

    subscript(button: ControllerButton) -> ControllerAction? {
        get { map[button.rawValue] }
        set { map[button.rawValue] = newValue }
    }

    /// Left stick drives and right stick turns the dome; those are fixed. Buttons are remappable.
    static let standard = ControllerBindings(map: [
        ControllerButton.b.rawValue: .emergencyStop,
        ControllerButton.menu.rawValue: .emergencyStop,
        ControllerButton.a.rawValue: .nextSound,
        ControllerButton.x.rawValue: .action(ActionMode.shakeHead.rawValue),
        ControllerButton.y.rawValue: .takePhoto,
        ControllerButton.leftShoulder.rawValue: .action(ActionMode.utilityArm.rawValue),
        ControllerButton.rightShoulder.rawValue: .action(ActionMode.propArm.rawValue),
        ControllerButton.dpadUp.rawValue: .action(ActionMode.shortLCD.rawValue),
        ControllerButton.dpadDown.rawValue: .action(ActionMode.longLCD.rawValue),
        ControllerButton.dpadLeft.rawValue: .action(ActionMode.projector1.rawValue),
        ControllerButton.dpadRight.rawValue: .action(ActionMode.projector2.rawValue),
        ControllerButton.options.rawValue: .toggleGentle,
    ])
}

struct AppSettings: Codable, Equatable {
    /// 0.1 ... 1.0. Applied to stick driving.
    var speedLimit: Double = 1.0
    /// Caps speed at `gentleSpeed` and asks before any action that makes the unit travel.
    var gentleMode = false
    var haptics = true
    var favouriteSounds: [Int] = []
    var showCamera = true
    /// Show the whole camera frame (letterboxed) instead of filling the screen and clipping.
    var cameraFit = false
    /// Lift brightness, contrast and colour of the picture on screen. Saved photos are untouched.
    var cameraBoost = true
    var hasSeenDrivingTips = false
    var lastUnitUUID: String?

    static let gentleSpeed = 0.35

    var effectiveSpeedLimit: Double { gentleMode ? min(speedLimit, Self.gentleSpeed) : speedLimit }
}

// MARK: - Tolerant decoding
//
// Saved data must survive app updates. A field added later (missing in old data) takes its
// default; a field or array element that cannot be read is skipped instead of failing the
// whole blob. Whatever is skipped is reported through `DecodeLoss` so `Persistence` can keep
// a copy of the original before anything overwrites it. The encoded form is unchanged
// (the synthesised `encode(to:)` is still used).

/// Set by the tolerant decoders when something could not be read and was replaced by a
/// default or left out. One per decode, passed in `JSONDecoder.userInfo`.
final class DecodeLoss: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "me.skitch.domepilot.decodeLoss")!
    private(set) var happened = false
    func note() { happened = true }
}

extension Decoder {
    func noteLoss() { (userInfo[DecodeLoss.key] as? DecodeLoss)?.note() }
}

/// Decodes one element without letting a failure escape, so an array can be read element
/// by element.
struct TolerantElement<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        do {
            value = try T(from: decoder)
        } catch {
            value = nil
            decoder.noteLoss()
        }
    }
}

/// An array read element by element: unreadable elements are left out.
struct TolerantArray<T: Decodable>: Decodable {
    let values: [T]
    init(from decoder: Decoder) throws {
        values = try [TolerantElement<T>](from: decoder).compactMap(\.value)
    }
}

extension KeyedDecodingContainer {
    /// The value for `key`; `fallback` when the key is missing (a field added later) or its
    /// value cannot be read (noted as a loss).
    func tolerant<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T, loss decoder: Decoder) -> T {
        guard contains(key) else { return fallback() }
        do {
            if try decodeNil(forKey: key) { return fallback() }
            return try decode(T.self, forKey: key)
        } catch {
            decoder.noteLoss()
            return fallback()
        }
    }

    /// An optional value: nil when missing or null; nil and a noted loss when unreadable.
    func tolerantOptional<T: Decodable>(_ key: Key, loss decoder: Decoder) -> T? {
        guard contains(key) else { return nil }
        do {
            return try decodeIfPresent(T.self, forKey: key)
        } catch {
            decoder.noteLoss()
            return nil
        }
    }

    /// An array read element by element; `fallback` when missing.
    func tolerantArray<T: Decodable>(_ key: Key, _ fallback: [T] = [], loss decoder: Decoder) -> [T] {
        guard contains(key) else { return fallback }
        do {
            if try decodeNil(forKey: key) { return fallback }
            return try decode(TolerantArray<T>.self, forKey: key).values
        } catch {
            decoder.noteLoss()
            return fallback
        }
    }
}

extension SavedUnit {
    private enum CodingKeys: String, CodingKey { case uuid, name, lastHost, lastConnected, isDemo }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Without its uuid a saved model is meaningless: the element is dropped (and noted).
        uuid = try c.decode(String.self, forKey: .uuid)
        name = c.tolerant(.name, "", loss: decoder)
        lastHost = c.tolerant(.lastHost, "", loss: decoder)
        lastConnected = c.tolerantOptional(.lastConnected, loss: decoder)
        isDemo = c.tolerant(.isDemo, false, loss: decoder)
    }
}

extension SavedSequence {
    private enum CodingKeys: String, CodingKey { case id, name, steps, loops }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.tolerant(.id, UUID(), loss: decoder)
        name = c.tolerant(.name, "", loss: decoder)
        steps = c.tolerantArray(.steps, loss: decoder)
        loops = c.tolerant(.loops, false, loss: decoder)
    }
}

extension ControllerBindings {
    private enum CodingKeys: String, CodingKey { case map }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = c.tolerant(.map, [String: TolerantElement<ControllerAction>](), loss: decoder)
        let map = raw.compactMapValues(\.value)
        // A controller must always have a Stop button; the remap screen never saves a map
        // without one, so a map that lost it falls back to the standard layout.
        if map.values.contains(.emergencyStop) {
            self.init(map: map)
        } else {
            if !raw.isEmpty { decoder.noteLoss() }
            self = .standard
        }
    }
}

extension AppSettings {
    private enum CodingKeys: String, CodingKey {
        case speedLimit, gentleMode, haptics, favouriteSounds, showCamera, cameraFit, cameraBoost, hasSeenDrivingTips, lastUnitUUID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        speedLimit = c.tolerant(.speedLimit, d.speedLimit, loss: decoder)
        gentleMode = c.tolerant(.gentleMode, d.gentleMode, loss: decoder)
        haptics = c.tolerant(.haptics, d.haptics, loss: decoder)
        favouriteSounds = c.tolerantArray(.favouriteSounds, d.favouriteSounds, loss: decoder)
        showCamera = c.tolerant(.showCamera, d.showCamera, loss: decoder)
        cameraFit = c.tolerant(.cameraFit, d.cameraFit, loss: decoder)
        cameraBoost = c.tolerant(.cameraBoost, d.cameraBoost, loss: decoder)
        hasSeenDrivingTips = c.tolerant(.hasSeenDrivingTips, d.hasSeenDrivingTips, loss: decoder)
        lastUnitUUID = c.tolerantOptional(.lastUnitUUID, loss: decoder)
    }
}

/// Tiny JSON-in-UserDefaults persistence. Everything this app stores is small.
///
/// It never destroys what it cannot read: when stored data fails to decode, or decodes only
/// partly, the original bytes are copied to a backup key first (see `backupKey(for:)`), so
/// the next save cannot overwrite the only copy.
struct Persistence {
    let defaults: UserDefaults

    /// Where a blob that could not be fully read is kept. If that key already holds a
    /// different blob, a numbered key is used so no earlier backup is lost either.
    static func backupKey(for key: String) -> String { key + ".unreadable" }

    func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        let loss = DecodeLoss()
        let decoder = JSONDecoder()
        decoder.userInfo[DecodeLoss.key] = loss
        do {
            let value = try decoder.decode(T.self, from: data)
            if loss.happened { keepUnreadable(data, key: key) }
            return value
        } catch {
            keepUnreadable(data, key: key)
            return nil
        }
    }

    /// An array read element by element, so one unreadable entry does not lose the rest.
    func loadList<T: Decodable>(_ type: T.Type, key: String) -> [T]? {
        load(TolerantArray<T>.self, key: key)?.values
    }

    private func keepUnreadable(_ data: Data, key: String) {
        let base = Self.backupKey(for: key)
        var candidate = base
        var number = 2
        while let existing = defaults.data(forKey: candidate) {
            if existing == data { return }
            candidate = "\(base).\(number)"
            number += 1
        }
        defaults.set(data, forKey: candidate)
    }

    func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    enum Key {
        static let units = "units.v1"
        static let sequences = "sequences.v1"
        static let bindings = "bindings.v1"
        static let settings = "settings.v1"
        static let identity = "identity.simulated.v1"
    }
}
