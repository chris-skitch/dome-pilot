import Foundation
import CoreGraphics

/// A decoded, upright frame ready to draw.
public struct UprightFrame: @unchecked Sendable {
    // CGImage is immutable, so sharing it between threads is safe.
    public let image: CGImage
    public let index: Int
    public let receivedAt: ContinuousClock.Instant
}

public enum UprightFrames {
    /// Decodes frames off the calling actor, newest only: while one frame is being decoded
    /// or drawn, older undelivered frames are dropped. Ends when `frames` ends or the
    /// returned stream is no longer consumed. Frames that fail to decode are skipped.
    public static func stream(from frames: AsyncStream<VideoFrame>) -> AsyncStream<UprightFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                for await frame in frames {
                    if Task.isCancelled { break }
                    guard let image = FrameDecoder.uprightImage(from: frame.jpeg) else { continue }
                    continuation.yield(UprightFrame(image: image, index: frame.index, receivedAt: frame.receivedAt))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension VideoFeed {
    /// Upright, decoded frames for display. Does not touch the main actor.
    public nonisolated func uprightFrames() -> AsyncStream<UprightFrame> {
        UprightFrames.stream(from: frames())
    }
}
