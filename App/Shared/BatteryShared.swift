import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

// Compiled into both the app and the widget extension, so it depends on nothing else in
// either. The app writes; the widgets only read.

/// The last battery reading the app saw, kept for the Home Screen and Lock Screen widgets.
/// The model can only be asked while the app is connected, so between sessions this is
/// all anyone knows, and the widgets always say when it was taken.
struct BatterySnapshot: Codable, Equatable, Sendable {
    var modelName: String
    /// 0...100.
    var level: Int
    var charge: ChargeState
    /// When the reading was taken or, once disconnected, when the model was last heard from.
    var takenAt: Date
    /// True when the app saved this while connected; set false as soon as it disconnects.
    /// iOS suspends the app without warning, so the widget also stops trusting it after
    /// `liveWindow` (see `isLive(at:)`).
    var connected: Bool = false

    /// While connected the app saves at least every 5 minutes, so a reading older than
    /// this means the app was suspended or closed.
    static let liveWindow: TimeInterval = 6 * 60

    /// Whether the widget should say "Connected" at this moment.
    func isLive(at date: Date) -> Bool {
        connected && date.timeIntervalSince(takenAt) < Self.liveWindow
    }

    var liveUntil: Date { takenAt.addingTimeInterval(Self.liveWindow) }

    enum ChargeState: String, Codable, Sendable {
        case notCharging, charging, full
    }

    var isOnCharge: Bool { charge != .notCharging }
    /// Matches the app's own "battery low" warning.
    var isLow: Bool { level < 20 && !isOnCharge }

    /// An SF Symbol for the level, matching the app's battery badge.
    var symbolName: String { Self.symbolName(level: level, onCharge: isOnCharge) }

    static func symbolName(level: Int?, onCharge: Bool) -> String {
        if onCharge { return "battery.100.bolt" }
        switch level ?? 100 {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }
}

extension BatterySnapshot {
    // Written by hand so readings saved by an earlier build (without `connected`) still load.
    private enum CodingKeys: String, CodingKey { case modelName, level, charge, takenAt, connected }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelName = try c.decode(String.self, forKey: .modelName)
        level = try c.decode(Int.self, forKey: .level)
        charge = try c.decode(ChargeState.self, forKey: .charge)
        takenAt = try c.decode(Date.self, forKey: .takenAt)
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected) ?? false
    }
}

/// The App Group container both sides can reach.
enum SharedStore {
    static let appGroup = "group.me.skitch.domepilot"
    static let widgetKind = "me.skitch.domepilot.battery"
    private static let snapshotKey = "batterySnapshot"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func loadSnapshot() -> BatterySnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(BatterySnapshot.self, from: data)
    }

    static func save(_ snapshot: BatterySnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
    }

    static func clearSnapshot() {
        defaults?.removeObject(forKey: snapshotKey)
    }
}

#if canImport(ActivityKit) && os(iOS)
/// The Live Activity shown while Dome Pilot is connected to a model: its battery on the
/// Lock Screen and in the Dynamic Island.
struct ConnectionActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        /// Nil until the model has reported it.
        var level: Int?
        var onCharge: Bool
        var connected: Bool
        var updatedAt: Date

        var isLow: Bool { (level ?? 100) < 20 && !onCharge }
        var symbolName: String { BatterySnapshot.symbolName(level: level, onCharge: onCharge) }
    }

    var modelName: String
}
#endif
