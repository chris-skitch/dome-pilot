import Foundation
import DomeProtocol

/// Implemented by the app with NEHotspotConfiguration. Nil in the simulator and in tests.
public protocol HotspotJoining: Sendable {
    func join(ssidPrefix: String, passphrase: String) async throws
    func leaveJoinedHotspot() async
}

public enum PairingError: Error, Sendable, Equatable {
    /// 401 / 411: not in direct mode and no pair window.
    case notAcceptingNewClients(resultCode: Int)
    /// Could not open a connection to the unit (after the connect retries).
    case unitNotFound
    case rejected(resultCode: Int)
    case wifiRejected(resultCode: Int)
    /// `waitForUnit` ran out of time.
    case unitDidNotRejoin
    /// No reply in time (or the socket closed before the reply), or `waitForProvisionedUnit` ran out of time.
    case timedOut
    /// No HotspotJoining, or the join failed: ask the person to join in Settings.
    case hotspotUnavailable
    /// The host has a live session in this app (it is in the `exclude` set). A second control
    /// socket can drop the live one, so no socket is opened.
    case sessionActive
}

/// The one-shot exchanges for pairing and Wi-Fi setup.
///
/// Every exchange opens its own short-lived control socket, does its work and closes it,
/// on every path. Never use it against a unit that has a live `RobotSession` from this
/// app: a second control socket from the same client can drop the first.
///
/// A connection attempt that fails (or does not connect within `connectTimeout`) is
/// retried up to `connectRetries` more times because the unit rate-limits new connections
/// (about one in two attempts gets through at 5 s spacing). The wait before retry n is
/// `retrySpacing` doubled each time, capped at twice `retrySpacing`: 5 s, 10 s, 10 s by default.
/// A host in `exclude()` (live session) is refused with `.sessionActive` before any socket is opened. A reply from the unit, including a rejection, is never retried.
public actor PairingCoordinator {
    private let identity: ClientIdentity
    private let transportFactory: any TransportFactory
    private let hotspot: (any HotspotJoining)?
    private let scanner: any UnitScanner
    private let time: TimeSource
    private let port: Int
    private let replyTimeout: Duration
    private let connectTimeout: Duration
    private let connectRetries: Int
    private let retrySpacing: Duration
    private let exclude: @Sendable () -> Set<String>

    public init(identity: ClientIdentity, transportFactory: any TransportFactory,
                hotspot: (any HotspotJoining)?, scanner: any UnitScanner,
                clock: any Clock<Duration> = ContinuousClock(),
                port: Int = ProtocolConstants.controlPort,
                replyTimeout: Duration = ProtocolConstants.requestTimeout,
                connectTimeout: Duration = .seconds(5),
                connectRetries: Int = 3,
                retrySpacing: Duration = .seconds(5),
                exclude: @escaping @Sendable () -> Set<String> = { [] }) {
        self.identity = identity
        self.transportFactory = transportFactory
        self.hotspot = hotspot
        self.scanner = scanner
        self.time = TimeSource(clock)
        self.port = port
        self.replyTimeout = replyTimeout
        self.connectTimeout = connectTimeout
        self.connectRetries = max(0, connectRetries)
        self.retrySpacing = retrySpacing
        self.exclude = exclude
    }

    // MARK: Direct mode

    /// Joins the unit's hotspot if a HotspotJoining was supplied (trying each prefix in
    /// ProtocolConstants.directModeSSIDPrefixes with the factory passphrase), else throws
    /// `.hotspotUnavailable`. Also throws `.hotspotUnavailable` when every prefix fails.
    public func joinDirectModeHotspot() async throws {
        guard let hotspot else { throw PairingError.hotspotUnavailable }
        for prefix in ProtocolConstants.directModeSSIDPrefixes {
            try Task.checkCancellation()
            do {
                try await hotspot.join(ssidPrefix: prefix, passphrase: ProtocolConstants.directModePassphrase)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch is HotspotJoinDeclined {
                // The person said no: asking again under the other spelling would only
                // put a second system alert in front of them.
                throw PairingError.hotspotUnavailable
            } catch {
                continue
            }
        }
        throw PairingError.hotspotUnavailable
    }

    // MARK: Registration

    /// Registers `identity` with a unit that is accepting new clients (direct mode, or
    /// local mode with the pair window open). One short-lived socket. Returns its state
    /// (empty if the reply carried none).
    public func register(host: String) async throws -> RobotState {
        try refuseIfSessionActive(host)
        let identity = self.identity
        let response = try await withConnection(host: host) { transport in
            try await self.grant(identity, on: transport)
        }
        return response.robot ?? RobotState()
    }

    /// Registers some other identity on its behalf (the v2 hub). Same exchange.
    public func register(_ other: ClientIdentity, host: String) async throws {
        try refuseIfSessionActive(host)
        _ = try await withConnection(host: host) { transport in
            try await self.grant(other, on: transport)
        }
    }

    // MARK: QR provisioning

    public nonisolated func makeProvisioningKey() -> String { Provisioning.makeKey() }

    public nonisolated func qrPayload(ssid: String, password: String, key: String) -> String {
        Provisioning.qrPayload(ssid: ssid, password: password, key: key)
    }

    /// Waits for a beacon with this key and ap_mode false. Throws `.timedOut`.
    public func waitForProvisionedUnit(key: String, timeout: Duration) async throws -> DiscoveredUnit {
        try await waitFor(timeout: timeout, error: .timedOut) { $0.key == key && !$0.directMode }
    }

    // MARK: Wi-Fi fallback (direct mode only; the firmware may not implement these)

    /// Authenticates, then `getWifiList` on the same socket. A non-zero result code throws `.rejected`.
    public func wifiNetworks(host: String) async throws -> [WifiScanEntry] {
        try refuseIfSessionActive(host)
        let identity = self.identity
        let timeout = replyTimeout
        return try await withConnection(host: host) { transport in
            _ = try await self.grant(identity, on: transport)
            let reply = try await self.request(.getWifiList, seq: 2, on: transport, timeout: timeout)
            guard reply.isOK else { throw PairingError.rejected(resultCode: reply.resultCode) }
            return reply.wifiList ?? []
        }
    }

    /// Authenticates, then `connectWifi` on the same socket (30 s reply timeout). A
    /// non-zero result code throws `.wifiRejected`. A password the unit cannot use (1–7
    /// characters) is refused before connecting, as `.wifiRejected(resultCode: 412)`.
    /// If the unit drops the socket instead of replying, this throws `.timedOut`; follow
    /// with `waitForUnit` to see whether it joined anyway.
    public func sendWifiCredentials(host: String, ssid: String, password: String) async throws {
        try refuseIfSessionActive(host)
        guard Provisioning.isAcceptablePassword(password) else {
            throw PairingError.wifiRejected(resultCode: ProtocolConstants.resultInvalidPassword)
        }
        let identity = self.identity
        _ = try await withConnection(host: host) { transport in
            _ = try await self.grant(identity, on: transport)
            let reply = try await self.request(.connectWifi(ssid: ssid, password: password), seq: 2,
                                               on: transport, timeout: ProtocolConstants.longRequestTimeout)
            guard reply.isOK else { throw PairingError.wifiRejected(resultCode: reply.resultCode) }
            return reply
        }
    }

    /// Waits for the unit with this uuid to show up on the local network (in local mode,
    /// not as a hotspot). Throws `.unitDidNotRejoin`.
    public func waitForUnit(uuid: String, timeout: Duration) async throws -> DiscoveredUnit {
        try await waitFor(timeout: timeout, error: .unitDidNotRejoin) { $0.uuid == uuid && !$0.directMode }
    }

    // MARK: Plumbing

    private func waitFor(timeout: Duration, error: PairingError,
                         _ matches: @escaping @Sendable (DiscoveredUnit) -> Bool) async throws -> DiscoveredUnit {
        let stream = scanner.units()
        let found = try await withDeadline(timeout, on: time) { () async -> DiscoveredUnit? in
            for await list in stream {
                if let unit = list.first(where: matches) { return unit }
            }
            return nil
        }
        guard let found, let found else { throw error }
        return found
    }

    private func refuseIfSessionActive(_ host: String) throws {
        if exclude().contains(host) { throw PairingError.sessionActive }
    }

    /// Opens a connected transport (with retries), runs `body`, and always closes it.
    private func withConnection<T: Sendable>(host: String,
                                             _ body: @Sendable (any RobotTransport) async throws -> T) async throws -> T {
        let transport = try await connect(host: host)
        do {
            let result = try await body(transport)
            await transport.close()
            return result
        } catch {
            await transport.close()
            throw error
        }
    }

    /// `retrySpacing`, then doubled, then held at double (5 s, 10 s, 10 s by default).
    private func retryDelay(beforeRetry n: Int) -> Duration {
        n <= 1 ? retrySpacing : retrySpacing * 2
    }

    private func connect(host: String) async throws -> any RobotTransport {
        for attempt in 0...connectRetries {
            if attempt > 0 { try await time.sleep(retryDelay(beforeRetry: attempt)) }
            let transport = transportFactory.makeTransport(host: host, port: port)
            do {
                let connected = try await withDeadline(connectTimeout, on: time, onTimeout: { await transport.close() }) {
                    try await transport.connect()
                    return true
                }
                if connected != nil { return transport }
            } catch is CancellationError {
                await transport.close()
                throw CancellationError()
            } catch {
                // fall through to close and retry
            }
            await transport.close()
        }
        throw PairingError.unitNotFound
    }

    /// `grantAccess` with seq 1. Maps 401/411 to `.notAcceptingNewClients`, others to `.rejected`.
    private func grant(_ identity: ClientIdentity, on transport: any RobotTransport) async throws -> CommandResponse {
        let reply = try await request(.grantAccess(uuid: identity.uuid, deviceName: identity.deviceName),
                                      seq: 1, on: transport, timeout: replyTimeout)
        switch reply.resultCode {
        case ProtocolConstants.resultOK:
            return reply
        case ProtocolConstants.resultUnauthorized, ProtocolConstants.resultNotInConnectionMode:
            throw PairingError.notAcceptingNewClients(resultCode: reply.resultCode)
        default:
            throw PairingError.rejected(resultCode: reply.resultCode)
        }
    }

    /// Sends `command` and waits for the reply with the same `cmd` and `seq` (a reply with
    /// no `seq` is also accepted: there is only one request in flight on these sockets).
    /// Other frames are ignored. Throws `.timedOut` on timeout or when the socket ends first.
    private func request(_ command: RobotCommand, seq: Int, on transport: any RobotTransport,
                         timeout: Duration) async throws -> CommandResponse {
        let name = command.name
        let text = command.wireText(seq: seq)
        do {
            let reply = try await withDeadline(timeout, on: time, onTimeout: { await transport.close() }) {
                try await transport.send(.text(text))
                while true {
                    guard case .text(let frame) = try await transport.receive() else { continue }
                    for message in InboundMessage.parse(frame: frame) {
                        if case .response(let response) = message, response.cmd == name,
                           response.seq == seq || response.seq == nil {
                            return response
                        }
                    }
                }
            }
            guard let reply else { throw PairingError.timedOut }
            return reply
        } catch let error as PairingError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairingError.timedOut
        }
    }
}

/// Thrown by a `HotspotJoining` when the person declined the system's request to join the
/// network. `joinDirectModeHotspot` then stops instead of trying the next name.
public struct HotspotJoinDeclined: Error, Sendable {
    public init() {}
}
