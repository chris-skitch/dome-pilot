import Foundation

/// Where the control session is in its life.
public enum ConnectionState: Sendable, Equatable {
    case idle, connecting, authenticating, connected
    /// Waiting to reconnect, or reconnecting. `attempt` counts from 1 since the last good connection.
    case reconnecting(attempt: Int)
    /// The identity is not on the unit's paired list. The session does not retry until `start()` is called again.
    case unauthorized
    /// `grantAccess` was refused with a result code other than 401. The session does not retry.
    case failed(String)
}

/// Why the motors were stopped. Recorded in the session log.
public enum StopReason: String, Sendable {
    case released, emergencyStop, controllerDisconnected, appBackgrounded
    case connectionLost, videoStalled, sessionEnded
}

/// One line of the session's diagnostics log.
public struct SessionLogEntry: Sendable, Identifiable, Equatable {
    public enum Direction: Sendable, Equatable { case sent, received, note }

    public let id: Int
    public let date: Date
    public let direction: Direction
    public let text: String

    public init(id: Int, date: Date, direction: Direction, text: String) {
        self.id = id
        self.date = date
        self.direction = direction
        self.text = text
    }
}

public enum SessionError: Error, Sendable, Equatable {
    case notConnected, timedOut, unauthorized
    case rejected(resultCode: Int)
    case useDriveAPI, forbidden
}
