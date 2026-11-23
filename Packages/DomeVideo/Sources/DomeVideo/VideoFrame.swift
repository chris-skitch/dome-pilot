import Foundation

/// One camera frame as received from the unit.
public struct VideoFrame: Sendable {
    /// The JPEG exactly as received (not rotated).
    public let jpeg: Data
    /// Increases by one per accepted frame, for the life of the feed.
    public let index: Int
    public let receivedAt: ContinuousClock.Instant

    public init(jpeg: Data, index: Int, receivedAt: ContinuousClock.Instant) {
        self.jpeg = jpeg
        self.index = index
        self.receivedAt = receivedAt
    }
}

public enum VideoState: Sendable, Equatable {
    case idle, connecting, streaming
    /// Was streaming; no frame for 1 s.
    case stalled
    /// Text frame streaming/421 or 423: another viewer has the camera. No auto-reconnect.
    case inUseElsewhere
    case failed(String)
}
