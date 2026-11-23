import Foundation
import DomeProtocol

/// The camera socket: connects, receives JPEG frames, detects stalls and reconnects.
///
/// The client never sends anything on this socket (not even pings).
public actor VideoFeed {
    /// Time without a frame, once streaming, after which the state becomes `.stalled`.
    public static let stallThreshold: Duration = .seconds(1)
    /// Length of a stall after which the connection is dropped and re-opened.
    public static let stallDropThreshold: Duration = .seconds(5)
    /// Time a connected socket may stay silent before its first frame; then it is dropped and retried.
    public static let firstFrameTimeout: Duration = .seconds(5)
    /// Delay between connection attempts.
    public static let retryInterval: Duration = .seconds(3)

    private let endpoint: UnitEndpoint
    private let transportFactory: any TransportFactory
    private let clock: any Clock<Duration>
    private let elapsed: @Sendable () -> Duration
    private let epoch: ContinuousClock.Instant

    private let stateBroadcaster = StateBroadcaster<VideoState>(.idle, buffer: 1, replaysCurrent: true)
    private let frameBroadcaster: StateBroadcaster<VideoFrame>

    private var runner: Task<Void, Never>?
    private var currentTransport: (any RobotTransport)?
    private var generation = 0
    private var nextIndex = 0
    private var lastFrameAt: Duration = .zero

    public init(endpoint: UnitEndpoint, transportFactory: any TransportFactory,
                clock: any Clock<Duration> = ContinuousClock()) {
        self.endpoint = endpoint
        self.transportFactory = transportFactory
        self.clock = clock
        self.elapsed = Self.makeElapsed(clock)
        self.epoch = ContinuousClock.now
        // The placeholder is never delivered: frame streams do not replay the current value.
        self.frameBroadcaster = StateBroadcaster(
            VideoFrame(jpeg: Data(), index: -1, receivedAt: ContinuousClock.now),
            buffer: 1, replaysCurrent: false)
    }

    private static func makeElapsed<C: Clock>(_ c: C) -> @Sendable () -> Duration where C.Duration == Duration {
        let start = c.now
        return { start.duration(to: c.now) }
    }

    /// Latest-frame-wins: a slow consumer skips frames, it never builds a backlog.
    public nonisolated func frames() -> AsyncStream<VideoFrame> { frameBroadcaster.stream() }

    /// Yields the current state first, then every change.
    public nonisolated func states() -> AsyncStream<VideoState> { stateBroadcaster.stream() }

    public nonisolated var currentState: VideoState { stateBroadcaster.current }

    /// Starts connecting. Idempotent while running. After `.inUseElsewhere` it tries again.
    public func start() {
        if runner != nil { return }
        generation += 1
        let gen = generation
        publish(.connecting, gen)
        runner = Task { [self] in await run(gen) }
    }

    /// Ends everything and returns to `.idle`. Safe to call twice.
    public func stop() async {
        generation += 1
        let task = runner
        runner = nil
        task?.cancel()
        await currentTransport?.close()
        await task?.value
        currentTransport = nil
        stateBroadcaster.send(.idle)
    }

    // MARK: - Run loop

    private func publish(_ state: VideoState, _ gen: Int) {
        guard gen == generation, stateBroadcaster.current != state else { return }
        stateBroadcaster.send(state)
    }

    private func run(_ gen: Int) async {
        defer { if gen == generation { runner = nil } }
        while !Task.isCancelled, gen == generation {
            publish(.connecting, gen)
            let outcome = await runConnection(gen)
            if outcome.refused || Task.isCancelled || gen != generation { return }
            // A connection that was streaming went away: the app keys its motor stop on
            // `.stalled`, so it must never go straight from `.streaming` to `.connecting`.
            if outcome.streamed { publish(.stalled, gen) }
            publish(.connecting, gen)
            do { try await clock.sleep(for: Self.retryInterval) } catch { return }
        }
    }

    /// One connection attempt. `refused` is true when the unit refused us (camera in use);
    /// `streamed` is true when at least one frame arrived on this connection.
    private func runConnection(_ gen: Int) async -> (refused: Bool, streamed: Bool) {
        let transport = transportFactory.makeTransport(host: endpoint.host, port: endpoint.videoPort)
        currentTransport = transport
        var refused = false
        var streamed = false
        var watchdog: Task<Void, Never>?
        var firstFrameTimer: Task<Void, Never>?
        defer { firstFrameTimer?.cancel() }
        do {
            try await transport.connect()
            firstFrameTimer = Task { [self] in await waitForFirstFrame(transport) }
            while !Task.isCancelled {
                let message = try await transport.receive()
                switch message {
                case .data(let data):
                    guard Self.looksLikeJPEG(data), gen == generation else { continue }
                    streamed = true
                    firstFrameTimer?.cancel()
                    lastFrameAt = elapsed()
                    let frame = VideoFrame(jpeg: data, index: nextIndex, receivedAt: epoch.advanced(by: lastFrameAt))
                    nextIndex += 1
                    publish(.streaming, gen)
                    frameBroadcaster.send(frame)
                    if watchdog == nil {
                        watchdog = Task { [self] in await watch(transport, gen) }
                    }
                case .text(let text):
                    let refusal = InboundMessage.parse(frame: text).contains {
                        if case .streamingRefused = $0 { return true } else { return false }
                    }
                    if refusal {
                        refused = true
                        publish(.inUseElsewhere, gen)
                        throw TransportError.closed(reason: "camera in use")
                    }
                }
            }
        } catch {
            // Connection ended or failed; handled below.
        }
        watchdog?.cancel()
        firstFrameTimer?.cancel()
        await transport.close()
        await watchdog?.value
        await firstFrameTimer?.value
        return (refused, streamed)
    }

    /// Drops a connected socket that delivers no frame within `firstFrameTimeout`.
    /// Cancelled as soon as the first frame arrives.
    private func waitForFirstFrame(_ transport: any RobotTransport) async {
        do { try await clock.sleep(for: Self.firstFrameTimeout) } catch { return }
        await transport.close()
    }

    /// Runs while streaming: flags a stall after 1 s and drops the connection after 5 s.
    private func watch(_ transport: any RobotTransport, _ gen: Int) async {
        while !Task.isCancelled, gen == generation {
            let age = elapsed() - lastFrameAt
            let wait: Duration
            if age >= Self.stallDropThreshold {
                await transport.close()
                return
            } else if age >= Self.stallThreshold {
                if stateBroadcaster.current == .streaming { publish(.stalled, gen) }
                wait = Self.stallDropThreshold - age
            } else {
                wait = Self.stallThreshold - age
            }
            do { try await clock.sleep(for: wait) } catch { return }
        }
    }

    static func looksLikeJPEG(_ data: Data) -> Bool {
        data.count >= 4 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    }
}
