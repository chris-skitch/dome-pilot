import Foundation

/// One WebSocket message.
public enum TransportMessage: Sendable, Equatable {
    case text(String)
    case data(Data)
}

public enum TransportError: Error, Sendable, Equatable {
    case notConnected
    case connectTimedOut
    case pingTimedOut
    case closed(reason: String)
}

/// A message-oriented connection to one of the unit's sockets.
///
/// This is the seam between the protocol logic and the network. There are three
/// implementations: `WebSocketTransport` (the real unit over the LAN), the in-process
/// demo unit, and, in v2, a connection via the hub.
///
/// Contract:
/// - `connect()` returns once the connection is usable, or throws.
/// - `receive()` suspends until the next message; after the connection ends it throws,
///   and keeps throwing on every later call.
/// - `close()` is idempotent and makes a pending `receive()` throw.
/// - A transport is single-use: after `close()` or a failure, make a new one.
public protocol RobotTransport: Sendable {
    func connect() async throws
    func send(_ message: TransportMessage) async throws
    func receive() async throws -> TransportMessage
    /// Sends a WebSocket ping and waits for the pong. Throws if none arrives.
    func ping() async throws
    func close() async
}

/// Makes transports. Inject this everywhere a connection is opened, so the same code
/// runs against the real unit, the demo unit and test fakes.
public protocol TransportFactory: Sendable {
    func makeTransport(host: String, port: Int) -> any RobotTransport
}

/// The identity this app presents to a unit. The UUID is generated once per install
/// and must be on the unit's paired list for control commands to be accepted.
public struct ClientIdentity: Sendable, Equatable, Codable {
    public var uuid: String
    public var deviceName: String

    public init(uuid: String, deviceName: String) {
        self.uuid = uuid
        self.deviceName = deviceName
    }

    public static func generate(deviceName: String) -> ClientIdentity {
        ClientIdentity(uuid: UUID().uuidString.lowercased(), deviceName: deviceName)
    }
}

/// Where a unit can be reached.
public struct UnitEndpoint: Sendable, Equatable, Hashable, Codable {
    public var host: String
    public var controlPort: Int
    public var videoPort: Int

    public init(host: String, controlPort: Int = ProtocolConstants.controlPort, videoPort: Int = ProtocolConstants.videoPort) {
        self.host = host
        self.controlPort = controlPort
        self.videoPort = videoPort
    }

    public static let directMode = UnitEndpoint(host: ProtocolConstants.directModeHost)
}
