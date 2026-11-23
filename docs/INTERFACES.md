# Module map and public interfaces

Five Swift packages under `Packages/`, each owned by one builder, each built and
tested on its own with `swift build` / `swift test` from its own folder. Every
package depends only on `DomeProtocol`. Packages do not import each other; the app
wires them together. This is what lets them be built in parallel.

General rules:

- Swift 6 language mode, strict concurrency, no warnings. No third-party dependencies.
- iOS 17 and macOS 14 (macOS only so `swift test` runs on the Mac). Guard UIKit/iOS-only code with `#if canImport(UIKit)` / `#if os(iOS)`.
- Tests use Swift Testing (`import Testing`). Time-dependent logic takes an injected `Clock` so tests do not sleep for real seconds.
- Every network connection goes through an injected `TransportFactory`. No module creates a `WebSocketTransport` directly.
- Streams: publish state with `StateBroadcaster` from DomeProtocol. A method that returns an `AsyncStream` returns `broadcaster.stream()`: a new, independent stream per call that yields the current value first. Buffers: 1 for state and frames, 500 for logs.
- Time in tests: `ManualClock` from DomeProtocol (`await clock.advance(by:)`). Do not write your own.
- Fast input (stick positions): `LatestValue` from DomeProtocol. See PROTOCOL.md safety rule 2a.
- Do not edit `Packages/DomeProtocol`. If it is missing something, say so in your report and work around it locally.
- Do not run `git commit`. The orchestrator commits.

The signatures below are the minimum the app relies on. Add what you need; do not
rename or remove these.

## DomeProtocol (done, shared)

`RobotCommand`, `InboundMessage`, `CommandResponse`, `RobotState`, `Beacon`,
`ActionMode`, `SoundClip`, `DriveMath`, `ProtocolConstants`, `RobotTransport`,
`TransportFactory`, `TransportMessage`, `TransportError`, `WebSocketTransport`,
`WebSocketTransportFactory`, `ClientIdentity`, `UnitEndpoint`, `JSONValue`,
`PairedClient`, `WifiScanEntry`, `SequenceStep`, `Provisioning`, `StateBroadcaster`,
`LatestValue`, `ManualClock`. Read the sources before you start; they are short.

Transport rules: do not call `receive()` concurrently on one transport; send one
ping at a time.

## DomeSession — control session and driving

```swift
public enum ConnectionState: Sendable, Equatable {
    case idle, connecting, authenticating, connected
    case reconnecting(attempt: Int)
    case unauthorized            // identity not on the unit's paired list; does not retry
    case failed(String)
}

public enum StopReason: String, Sendable {
    case released, emergencyStop, controllerDisconnected, appBackgrounded
    case connectionLost, videoStalled, sessionEnded
}

public struct SessionLogEntry: Sendable, Identifiable {   // for the diagnostics screen
    public enum Direction: Sendable { case sent, received, note }
    // id, date, direction, text
}

public actor RobotSession {
    public init(endpoint: UnitEndpoint, identity: ClientIdentity,
                transportFactory: any TransportFactory,
                clock: any Clock<Duration> = ContinuousClock())

    public nonisolated func connectionStates() -> AsyncStream<ConnectionState>
    public nonisolated func robotStates() -> AsyncStream<RobotState>
    public nonisolated func log() -> AsyncStream<SessionLogEntry>

    /// Connects, authenticates, then keeps the session alive (ping, user_control,
    /// reconnect with backoff) until `stop()`.
    public func start()
    /// Stops the motors, sends user_control false, closes. Safe to call twice.
    public func stop() async

    /// The unit moved to a new address (seen in a beacon). Reconnects there.
    public func updateEndpoint(_ endpoint: UnitEndpoint)

    /// Throws `SessionError.useDriveAPI` for move / head-dir (typed or raw) and
    /// `SessionError.forbidden` for the never-send list.
    public func send(_ command: RobotCommand) async throws
    /// `timeout` nil = 10 s, or 30 s for connectWifi.
    public func request(_ command: RobotCommand, timeout: Duration?) async throws -> CommandResponse

    // Driving. Synchronous and nonisolated on purpose: they write a LatestValue box
    // that the send loops read, so a release can never be overtaken by an older value.
    // They never throw; with no connection they do nothing.
    /// x: -1 left … 1 right. y: -1 back … 1 forward. (0, 0) means released.
    public nonisolated func setDrive(x: Double, y: Double)
    /// -1, 0 or 1.
    public nonisolated func setDome(direction: Int)
    /// Cancels and awaits the loops and any sequence, then sends the stop frames
    /// (PROTOCOL.md safety rule 2). `.emergencyStop` always sends move 0, head-dir 0 and mode 0.
    public func stopAll(reason: StopReason) async
    /// 0.1 … 1.0
    public nonisolated func setSpeedLimit(_ limit: Double)
    public nonisolated var isDriving: Bool { get }

    // Built-in actions and sequences live here so that stopAll can cancel them.
    /// Sends a `mode` and remembers that an action may be running (so a stop sends mode 0).
    public func runAction(_ mode: ActionMode) async throws
    /// Runs the steps in order, waiting `effectiveSeconds` after each. Replaces any running sequence.
    public func runSequence(_ steps: [SequenceStep], loop: Bool) async throws
    public func cancelSequence() async
    /// Index of the step in progress, nil when no sequence is running.
    public nonisolated func sequenceProgress() -> AsyncStream<Int?>
}

public enum SessionError: Error, Sendable, Equatable {
    case notConnected, timedOut, unauthorized
    case rejected(resultCode: Int)
    case useDriveAPI, forbidden
}
```

Lifecycle: `start()` after `stop()` is allowed and begins a fresh connection (the
`seq` counter carries on). After `stop()` the state is `.idle`. Reconnect: backoff
1 s, 2 s, 4 s, then every 5 s, indefinitely, state `.reconnecting(attempt:)`; never
give up by itself (the unit may simply be switched off), but `.unauthorized` stops
retrying. After any reconnect the stick is treated as released until the person lets
go and presses again (safety rule 3). State frames older than the one held are dropped.

Owns: the reconnect policy, `seq` numbering and reply matching, the 300 ms / 200 ms /
3 s / 4 s loops, actions and sequences, and every rule in PROTOCOL.md "Timing rules"
and "Safety rules". Only one RobotSession per unit exists at a time.

## DomeDiscovery — finding, pairing, Wi-Fi setup

```swift
public struct DiscoveredUnit: Sendable, Identifiable, Equatable, Codable {
    public enum Source: String, Sendable, Codable { case beacon, sweep, manual, demo }
    // id (= uuid when known, else host), uuid?, name, host, directMode, lastSeen, source
}

public protocol UnitScanner: Sendable {
    /// Scanning starts with the first iteration and stops when the stream is dropped.
    func units() -> AsyncStream<[DiscoveredUnit]>
}
public struct BeaconScanner: UnitScanner            // UDP 8090
public struct SubnetSweeper: UnitScanner            // probes port 8887 across the local /24, gently
public struct CombinedScanner: UnitScanner          // merges, de-duplicates by uuid, expires stale entries

/// One unauthenticated `paired_list` → `gin`. Used by the sweeper and by manual entry.
public func probeUnit(host: String, transportFactory: any TransportFactory) async -> DiscoveredUnit?

public protocol IdentityStore: Sendable {
    func load() -> ClientIdentity?
    func save(_ identity: ClientIdentity) throws
}
public struct KeychainIdentityStore: IdentityStore
public final class InMemoryIdentityStore: IdentityStore

/// Implemented by the app with NEHotspotConfiguration. Nil in the simulator and in tests.
public protocol HotspotJoining: Sendable {
    func join(ssidPrefix: String, passphrase: String) async throws
    func leaveJoinedHotspot() async
}

public enum PairingError: Error, Sendable, Equatable {
    case notAcceptingNewClients(resultCode: Int)   // 401 / 411: not in direct mode and no pair window
    case unitNotFound, rejected(resultCode: Int)
    case wifiRejected(resultCode: Int), unitDidNotRejoin, timedOut
    case hotspotUnavailable                        // no HotspotJoining, or the join failed: ask the person to join in Settings
}

public actor PairingCoordinator {
    public init(identity: ClientIdentity, transportFactory: any TransportFactory,
                hotspot: (any HotspotJoining)?, scanner: any UnitScanner,
                clock: any Clock<Duration> = ContinuousClock())

    /// Joins the unit's hotspot if a HotspotJoining was supplied (trying each prefix in
    /// ProtocolConstants.directModeSSIDPrefixes), else throws `.hotspotUnavailable`.
    public func joinDirectModeHotspot() async throws
    /// Registers `identity` with a unit that is accepting new clients (direct mode, or
    /// local mode with the pair window open). One short-lived socket. Returns its state.
    public func register(host: String) async throws -> RobotState
    /// Registers some other identity on its behalf (the v2 hub). Same exchange.
    public func register(_ other: ClientIdentity, host: String) async throws

    // QR provisioning (the model's local-mode flow). The app draws the QR code.
    public nonisolated func makeProvisioningKey() -> String
    public nonisolated func qrPayload(ssid: String, password: String, key: String) -> String
    /// Waits for a beacon with this key and ap_mode false.
    public func waitForProvisionedUnit(key: String, timeout: Duration) async throws -> DiscoveredUnit

    // Optional fallback, direct mode only; the firmware may not implement these.
    public func wifiNetworks(host: String) async throws -> [WifiScanEntry]
    public func sendWifiCredentials(host: String, ssid: String, password: String) async throws

    /// Waits for the unit with this uuid to show up on the local network.
    public func waitForUnit(uuid: String, timeout: Duration) async throws -> DiscoveredUnit
}
```

Paired-client listing and unpairing are NOT here: they need the authenticated control
socket, and a second socket can drop the live session. The app does them with
`RobotSession.request(.pairedList / .unpair(uuid:))` and `CommandResponse.pairedClients`.

Never open a socket to a host that has a live RobotSession: `SubnetSweeper` and
`CombinedScanner` take an `exclude: @Sendable () -> Set<String>` of hosts to skip, and
the app keeps it current. The beacon scanner needs Apple's multicast entitlement on a
real device, so it must fail quietly and report that it is unavailable
(`public var beaconAvailability: AsyncStream<Bool>` or similar) so the app can lean
on the sweep and manual entry.

Owns: beacon listening, the entitlement-free fallbacks, the pairing exchanges, QR
provisioning, connection-attempt pacing for these one-shot exchanges. The app owns
the screens, the QR image and the wording.

## DomeVideo — camera

```swift
public struct VideoFrame: Sendable {
    public let jpeg: Data          // exactly as received (not rotated)
    public let index: Int
    public let receivedAt: ContinuousClock.Instant
}

public enum VideoState: Sendable, Equatable {
    case idle, connecting, streaming
    case stalled                   // was streaming; no frame for 1 s
    case inUseElsewhere            // text frame streaming/421 or 423: another viewer has the camera. No auto-reconnect
    case failed(String)
}

public actor VideoFeed {
    public init(endpoint: UnitEndpoint, transportFactory: any TransportFactory,
                clock: any Clock<Duration> = ContinuousClock())
    /// Latest-frame-wins: a slow consumer skips frames, it never builds a backlog.
    public nonisolated func frames() -> AsyncStream<VideoFrame>
    public nonisolated func states() -> AsyncStream<VideoState>
    public func start()
    public func stop() async
}

/// Decodes and rotates a frame 90° clockwise for display.
public enum FrameDecoder { public static func uprightImage(from jpeg: Data) -> CGImage? }

/// Records upright frames to an .mp4 (AVAssetWriter), timed by `receivedAt`.
public actor FrameRecorder {
    public init(outputURL: URL)
    public func append(_ frame: VideoFrame) async throws
    public func finish() async throws -> URL
}
/// Encodes one upright frame as JPEG data ready for the photo library.
public enum Snapshot { public static func jpegData(from frame: VideoFrame) -> Data? }
```

Owns: the camera socket, reconnection, stall detection (the app uses `.stalled` to
stop the motors), decoding, recording. Saving to the photo library is the app's job.
The client never sends anything on the camera socket. Reconnect every 3 s while not
connected, except after `.inUseElsewhere` (the app offers a retry button).

## DomeDemo — the in-process simulated unit

```swift
public final class DemoUnit: TransportFactory, Sendable {
    public init(name: String = "Demo unit", clock: any Clock<Duration> = ContinuousClock())
    public func makeTransport(host: String, port: Int) -> any RobotTransport   // 8887 and 12121
    public var beacon: Beacon { get }
    public func receivedCommands() async -> [String]      // wire text, oldest first
    public func currentState() async -> RobotState
    public func isDriving() async -> Bool
    public func inject(_ fault: DemoFault) async
    public func clearFaults() async
    public func setDirectMode(_ on: Bool) async
    /// Simulates the unit having read a provisioning QR code: its beacon gains this key.
    public func simulateProvisioning(key: String) async
    /// Beacons as the unit would broadcast them (about every 1.5 s), for the app's demo scanner.
    public func beacons() -> AsyncStream<Beacon>
}

public enum DemoFault: Sendable, Equatable {
    case dropControl, stallVideo, refuseConnections, unauthorized
    case slowReplies(Duration), videoInUse, openPairWindow
}
```

Follows "The simulated unit must behave like this" in PROTOCOL.md exactly. Draws its
own camera frames with CoreGraphics: an original test card that makes driving and
dome movement visible (for example a horizon that pans as the dome turns), with no
third-party imagery.

## sim/fake_r2.py — the network-level simulated unit

Python 3.9, standard library plus `websockets` (15.x is installed). Same behaviour
contract. Command line:

```
python3 sim/fake_r2.py [--host 127.0.0.1] [--control-port 8887] [--video-port 12121]
                       [--beacon-port 8090] [--no-beacon] [--direct-mode]
                       [--paired UUID ...] [--log FILE] [--admin-port 8899]
```

                       [--silence-timeout-ms 600]

A small HTTP admin port lets tests read the command log and state, inject the faults
named in `DemoFault` (same names), open the pair window and simulate a QR join.
Ports are options so several instances can run side by side in tests.
