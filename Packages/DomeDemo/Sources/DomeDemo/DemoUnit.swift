import Foundation
import DomeProtocol

/// Faults a test (or the demo screen) can switch on. Same names as `sim/fake_r2.py`.
public enum DemoFault: Sendable, Equatable {
    /// One-shot: closes every open control socket. The unit accepts new connections straight away.
    case dropControl
    /// Persistent until `clearFaults()`: the camera socket stays open but sends no frames.
    case stallVideo
    /// Persistent: new connections (control and camera) fail. Open sockets are unaffected.
    case refuseConnections
    /// Persistent: every `grantAccess` is answered 401 and the socket closed, even for paired clients.
    case unauthorized
    /// Persistent: replies carrying `resultCode`, and pongs, are delayed by this long.
    case slowReplies(Duration)
    /// Persistent: another viewer holds the camera, so a new viewer gets the 421 text frame and is closed.
    case videoInUse
    /// One-shot: the pair window opens for 30 s (`clearFaults()` closes it again).
    case openPairWindow
    /// Persistent until `clearFaults()`: every other new control connection attempt (the 1st, 3rd, ...
    /// since the fault was switched on) is refused at once, modelling the real unit's roughly 1-in-2
    /// success rate. Camera connections are not affected.
    case rateLimitConnections
}

/// The in-process simulated unit, for the app's demo mode and for other modules' tests.
///
/// Implements the behaviour contract in PROTOCOL.md ("The simulated unit must behave like
/// this") except the UDP beacon, which is exposed as `beacons()`. Safe to use from any
/// number of tasks: all state lives behind one lock inside `DemoCore`.
///
/// Ports: `makeTransport` returns the control socket for 8887 and the camera socket for
/// 12121, whatever the host. Any other port gives a transport whose `connect()` fails.
public final class DemoUnit: TransportFactory, Sendable {
    /// A fixed identity, so a saved demo unit is recognised again on the next launch.
    public static let defaultUUID = "00000000-0000-4000-8000-0000d03e0001"

    private let core: DemoCore

    /// - Parameters:
    ///   - silenceTimeout: how long without a `move` / `head-dir` before the unit stops (default 600 ms).
    ///   - paired: clients already on the unit's paired list.
    ///   - directMode: starts as its own hotspot (accepts any new client).
    ///   - battery: starting charge in percent; it drains by 1 point a minute.
    public init(name: String = "Demo unit",
                clock: any Clock<Duration> = ContinuousClock(),
                uuid: String = DemoUnit.defaultUUID,
                silenceTimeout: Duration = .milliseconds(600),
                paired: [ClientIdentity] = [],
                directMode: Bool = false,
                localAddress: String = "192.168.1.50",
                battery: Int = 92) {
        core = DemoCore(name: name, uuid: uuid, clock: clock, silenceTimeout: silenceTimeout,
                        paired: paired, directMode: directMode, localAddress: localAddress, battery: battery)
    }

    public func makeTransport(host: String, port: Int) -> any RobotTransport {
        core.makeTransport(host: host, port: port)
    }

    public var beacon: Beacon { core.beacon }

    /// Wire text of everything received on the control socket, oldest first.
    public func receivedCommands() async -> [String] { core.commandLog().map(\.text) }

    public func currentState() async -> RobotState { core.state() }
    /// Whether the wheels are being driven by `move` frames: a non-zero power accepted within the silence
    /// timeout and not ended by a power-0 `move` or `mode` 0. It does NOT cover travelling built-in
    /// actions (patrol, dance, ...); use `isTravellingInAction()` for those. `user_control` false and a
    /// manual-control lapse do not end wheel motion either, only the silence timeout does.
    public func isDriving() async -> Bool { core.isDriving() }

    public func inject(_ fault: DemoFault) async { core.inject(fault) }

    /// Switches off every persistent fault and closes the pair window. Does not power the unit on.
    public func clearFaults() async { core.clearFaults() }

    /// Direct mode: the unit is its own hotspot (192.168.43.1, `ap_mode` true) and accepts any new client.
    /// Open connections are not dropped when the mode changes.
    public func setDirectMode(_ on: Bool) async { core.setDirectMode(on) }

    /// Simulates the unit having read a provisioning QR code: its beacon gains this key,
    /// `ap_mode` becomes false and the unit is in local mode.
    public func simulateProvisioning(key: String) async { core.simulateProvisioning(key: key) }

    /// Beacons as the unit would broadcast them: one at once, then every 1.5 s, none while powered off.
    public func beacons() -> AsyncStream<Beacon> { core.beaconStream() }

    // MARK: Inspection helpers for tests

    /// Every received command with its arrival time (since the unit was created) and parsed `cmd` / `seq`.
    public func commandLog() async -> [DemoLoggedCommand] { core.commandLog() }
    /// Arrival times of every `move` received, accepted or not.
    public func moveTimestamps() async -> [Duration] { core.commandLog().filter { $0.command == "move" }.map(\.at) }
    /// Arrival times of every `head-dir` received.
    public func headDirTimestamps() async -> [Duration] { core.commandLog().filter { $0.command == "head-dir" }.map(\.at) }
    /// Whether a dome turn is in progress (a non-zero `head-dir` within the silence timeout).
    public func isDomeTurning() async -> Bool { core.isDomeTurning() }
    /// Whether any built-in action (travelling or not) is still running.
    public func isInAction() async -> Bool { !core.currentActions().isEmpty }
    /// Whether a travelling built-in action started by a `mode` command may still be running: from the
    /// command until `mode` 0 or the action's table duration (patrol: 30 s), whichever comes first.
    public func isTravellingInAction() async -> Bool { core.currentActions().contains { $0.movesUnit } }
    /// Running actions, oldest first.
    public func currentActions() async -> [ActionMode] { core.currentActions() }
    /// Whether `move` / `head-dir` are currently accepted (a `user_control: true` within 12 s).
    public func isControlEnabled() async -> Bool { core.isControlEnabled() }
    public func isPairWindowOpen() async -> Bool { core.isPairWindowOpen() }
    public func pairedClients() async -> [PairedClient] { core.pairedClients() }
    /// Puts a client on the paired list directly.
    public func pair(_ identity: ClientIdentity) async { core.pair(identity) }
    /// Default on: when a control socket authenticates with a UUID that already has a live authenticated
    /// control socket, the older socket is closed (what the real unit does). Switch off to allow duplicates.
    public func setSecondSocketDropsFirst(_ on: Bool) async { core.setSecondSocketDropsFirst(on) }
    public func setSilenceTimeout(_ timeout: Duration) async { core.setSilenceTimeout(timeout) }
    /// The number of open control and camera sockets.
    public func connectionCounts() async -> (control: Int, camera: Int) { core.connectionCounts() }
    /// Every control-socket `connect()` the unit has seen since it was created, including the ones it
    /// refused (`refuseConnections`, `rateLimitConnections`, powered off). Camera sockets are not counted.
    public func controlConnectionAttempts() async -> Int { core.controlConnectionAttempts() }
    /// Open control sockets whose `grantAccess` the unit accepted.
    public func authenticatedControlSockets() async -> Int { core.authenticatedControlSockets() }
    /// The most control sockets that were open and authenticated at the same moment since the unit was
    /// created (counted as each `grantAccess` is accepted, after any older same-UUID socket was dropped).
    public func maxConcurrentAuthenticatedControlSockets() async -> Int {
        core.maxConcurrentAuthenticatedControlSockets()
    }
    /// Camera frames generated so far (none are generated while nobody is on the camera socket).
    public func cameraFramesGenerated() async -> Int { core.cameraStats().frames }
    /// Anything a client sent on the camera socket (a correct client sends nothing).
    public func receivedOnCamera() async -> [TransportMessage] { core.cameraReceivedMessages() }
    /// Where the unit has driven and which way the dome faces, as drawn on the test card.
    public func cameraPose() async -> DemoPose { core.cameraPose() }
    /// State frames pushed to clients so far.
    public func ginCount() async -> Int { core.ginCount() }

    // MARK: Power

    /// The unit powers off as if the `power` command had been received: every socket closes
    /// and new connections fail (`connectTimedOut`) until `powerOn()`.
    public func powerOff() async { core.powerOff() }
    /// Brings a powered-off unit back (mode 2, motion and actions cleared, paired list kept).
    public func powerOn() async { core.powerOn() }
    public func isPoweredOn() async -> Bool { core.isPoweredOn() }
}
