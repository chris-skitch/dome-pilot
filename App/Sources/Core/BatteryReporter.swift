import ActivityKit
import Foundation
import Observation
import WidgetKit
import DomeProtocol
import DomeSession

/// Keeps the battery widgets and the connection Live Activity up to date while the app is
/// connected to a model. The demo model is never shown on either.
///
/// The app can only learn the battery while it is running and connected, so:
/// - the widget shows the last saved reading and how long ago it was taken;
/// - the Live Activity is refreshed about once a minute while connected and goes stale two
///   minutes after its last refresh, so once iOS suspends the app it shows "Not connected"
///   with the time it was last seen, instead of an old level presented as current.
@MainActor
final class BatteryReporter {
    private weak var connection: UnitConnection?
    /// The running Live Activity, by id. `Activity` isn't Sendable, so it is looked up again
    /// off the main actor whenever it is updated or ended.
    private var activityID: String?
    private var lastSaved: BatterySnapshot?
    private var lastState: ConnectionActivityAttributes.ContentState?
    private var lastConnectedAt: Date = .now
    /// When this run of the app last heard from a connected model; nil until it has.
    private var lastHeardAt: Date?
    private var refreshTask: Task<Void, Never>?

    static let refreshInterval: Duration = .seconds(60)
    static let staleAfter: TimeInterval = 120
    static let resaveAfter: TimeInterval = 5 * 60

    init() {
        // An activity left over from a previous run (the app was closed or crashed while
        // connected) describes a connection that no longer exists.
        Task { await Self.endActivities(matching: nil) }
        lastSaved = SharedStore.loadSnapshot()
    }

    /// Starts following a new connection.
    func watch(_ connection: UnitConnection) {
        guard !connection.isDemo else { return }
        self.connection = connection
        lastState = nil
        observe(connection)
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                guard let self, let connection = self.connection else { return }
                self.update(from: connection, forcePush: true)
            }
        }
    }

    /// The person disconnected on purpose: take the Live Activity away.
    func ended(_ connection: UnitConnection) async {
        guard self.connection === connection else { return }
        update(from: connection, forcePush: false)
        markDisconnected()
        self.connection = nil
        refreshTask?.cancel(); refreshTask = nil
        let finished = activityID
        activityID = nil
        lastState = nil
        if let finished { await Self.endActivities(matching: finished) }
    }

    private func observe(_ connection: UnitConnection) {
        guard self.connection === connection else { return }
        withObservationTracking {
            _ = connection.robot
            _ = connection.connection
        } onChange: { [weak self, weak connection] in
            Task { @MainActor in
                guard let self, let connection else { return }
                self.observe(connection)
            }
        }
        update(from: connection, forcePush: false)
    }

    private func update(from connection: UnitConnection, forcePush: Bool) {
        let connected = connection.connection == .connected
        let robot = connection.robot
        let name = displayName(connection)
        let onCharge = robot.charging == .charging || robot.charging == .full
        if connected { lastConnectedAt = .now; lastHeardAt = .now }

        if connected, let level = robot.battery {
            save(BatterySnapshot(modelName: name, level: max(0, min(100, level)),
                                 charge: charge(robot.charging), takenAt: .now, connected: true))
        } else if !connected {
            markDisconnected()
        }

        let state = ConnectionActivityAttributes.ContentState(
            level: robot.battery, onCharge: onCharge, connected: connected, updatedAt: lastConnectedAt)
        pushActivity(name: name, state: state, force: forcePush)
    }

    // MARK: Widget

    /// The widget's status light goes grey: "Last seen" at the last moment the model was heard from.
    private func markDisconnected() {
        guard var last = lastSaved, last.connected else { return }
        last.connected = false
        if let lastHeardAt { last.takenAt = max(last.takenAt, lastHeardAt) }
        save(last)
    }

    private func save(_ snapshot: BatterySnapshot) {
        if let last = lastSaved, last.modelName == snapshot.modelName, last.level == snapshot.level,
           last.charge == snapshot.charge, last.connected == snapshot.connected,
           snapshot.takenAt.timeIntervalSince(last.takenAt) < Self.resaveAfter {
            return
        }
        SharedStore.save(snapshot)
        lastSaved = snapshot
        WidgetCenter.shared.reloadTimelines(ofKind: SharedStore.widgetKind)
    }

    // MARK: Live Activity

    private func pushActivity(name: String, state: ConnectionActivityAttributes.ContentState, force: Bool) {
        let content = ActivityContent(state: state, staleDate: .now.addingTimeInterval(Self.staleAfter))
        if let activityID {
            // Only send when something visible changed, or for the regular refresh that
            // keeps it from going stale while connected.
            guard force || !sameVisible(state, lastState) else { return }
            lastState = state
            Task { await Self.updateActivity(id: activityID, with: content) }
            return
        }
        // Start once the model is properly connected and has said how its battery is.
        guard state.connected, state.level != nil,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activityID = try Activity.request(attributes: ConnectionActivityAttributes(modelName: name),
                                              content: content, pushType: nil).id
            lastState = state
        } catch {
            // Live Activities switched off or the system limit reached: the widget still works.
        }
    }

    private func sameVisible(_ a: ConnectionActivityAttributes.ContentState,
                             _ b: ConnectionActivityAttributes.ContentState?) -> Bool {
        guard let b else { return false }
        return a.level == b.level && a.onCharge == b.onCharge && a.connected == b.connected
    }

    /// Ends the activity with this id, or every one of ours when `id` is nil.
    nonisolated private static func endActivities(matching id: String?) async {
        for activity in Activity<ConnectionActivityAttributes>.activities where id == nil || activity.id == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    nonisolated private static func updateActivity(id: String,
                                                   with content: ActivityContent<ConnectionActivityAttributes.ContentState>) async {
        for activity in Activity<ConnectionActivityAttributes>.activities where activity.id == id {
            await activity.update(content)
        }
    }

    // MARK: Helpers

    private func displayName(_ connection: UnitConnection) -> String {
        let name = connection.unit.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "My model") : name
    }

    private func charge(_ state: ChargingState?) -> BatterySnapshot.ChargeState {
        switch state {
        case .charging: .charging
        case .full: .full
        default: .notCharging
        }
    }
}
