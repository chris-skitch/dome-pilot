import Foundation

/// Holds a current value and fans it out to any number of `AsyncStream`s.
///
/// This is how every module publishes state. Each `stream()` call returns an independent
/// stream that yields the current value first and then every later one, keeping only the
/// newest `buffer` values for a slow consumer. Safe to use from any isolation domain,
/// including `nonisolated` methods on actors.
public final class StateBroadcaster<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]
    private let buffer: Int
    private let replaysCurrent: Bool

    /// - Parameters:
    ///   - buffer: newest values kept for a slow consumer (1 for state, more for logs).
    ///   - replaysCurrent: whether a new stream starts with the current value. False for event streams.
    public init(_ initial: Value, buffer: Int = 1, replaysCurrent: Bool = true) {
        self.value = initial
        self.buffer = max(1, buffer)
        self.replaysCurrent = replaysCurrent
    }

    public var current: Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    public func send(_ newValue: Value) {
        lock.lock()
        value = newValue
        let targets = Array(continuations.values)
        lock.unlock()
        for c in targets { c.yield(newValue) }
    }

    /// Atomically reads, changes and publishes the value.
    public func update(_ change: (inout Value) -> Void) {
        lock.lock()
        change(&value)
        let newValue = value
        let targets = Array(continuations.values)
        lock.unlock()
        for c in targets { c.yield(newValue) }
    }

    public func stream() -> AsyncStream<Value> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(buffer)) { continuation in
            lock.lock()
            continuations[id] = continuation
            let now = value
            lock.unlock()
            if replaysCurrent { continuation.yield(now) }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations[id] = nil
                self.lock.unlock()
            }
        }
    }

    /// Ends every stream. Call when the owner is finished for good.
    public func finish() {
        lock.lock()
        let targets = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        for c in targets { c.finish() }
    }
}

/// A latest-value box for input that arrives faster than it is consumed (stick positions).
/// Writers never wait and never queue: a later write always replaces an earlier one, so a
/// "released" value can never be overtaken by an older "held" value.
public final class LatestValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    public init(_ initial: Value) { value = initial }

    public func set(_ newValue: Value) {
        lock.lock(); value = newValue; lock.unlock()
    }

    public func get() -> Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

/// A clock that only moves when a test tells it to. Inject it wherever a module takes
/// `any Clock<Duration>`, then drive time with `advance(by:)`.
public final class ManualClock: Clock, @unchecked Sendable {
    public struct Instant: InstantProtocol {
        public var offset: Duration
        public init(offset: Duration = .zero) { self.offset = offset }
        public func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        public func duration(to other: Instant) -> Duration { other.offset - offset }
        public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: Int
        let deadline: Instant
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current = Instant()
    private var sleepers: [Sleeper] = []
    private var cancelledBeforeArming: Set<Int> = []
    private var nextID = 0

    public init() {}

    public var now: Instant {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    public var minimumResolution: Duration { .zero }

    /// Number of tasks currently suspended in `sleep`.
    public var sleeperCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sleepers.count
    }

    public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()
        let id = lock.withLock { () -> Int in
            nextID += 1
            return nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelledBeforeArming.remove(id) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                } else if deadline <= current {
                    lock.unlock()
                    continuation.resume()
                } else {
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            if let index = sleepers.firstIndex(where: { $0.id == id }) {
                let sleeper = sleepers.remove(at: index)
                lock.unlock()
                sleeper.continuation.resume(throwing: CancellationError())
            } else {
                cancelledBeforeArming.insert(id)
                lock.unlock()
            }
        }
    }

    /// Moves time forward, waking sleepers in deadline order and giving woken tasks a
    /// chance to run (and to sleep again) before moving on.
    public func advance(by duration: Duration) async {
        let target = now.advanced(by: duration)
        while true {
            let due = takeDue(upTo: target)
            guard let due else { break }
            for sleeper in due { sleeper.continuation.resume() }
            await Self.settle()
        }
        await Self.settle()
    }

    /// Moves `current` to the next deadline at or before `target` and returns the sleepers
    /// due then; or moves it to `target` and returns nil when none are left.
    private func takeDue(upTo target: Instant) -> [Sleeper]? {
        lock.lock(); defer { lock.unlock() }
        guard let next = sleepers.map(\.deadline).min(), next <= target else {
            current = max(current, target)
            return nil
        }
        current = max(current, next)
        let due = sleepers.filter { $0.deadline <= current }
        sleepers.removeAll { $0.deadline <= current }
        return due
    }

    /// Yields repeatedly so that tasks made runnable get scheduled.
    public static func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }
}

/// Wi-Fi provisioning by QR code, the model's own local-mode setup: the app
/// shows a QR code, the unit's camera reads it, the unit joins the network and then
/// broadcasts a beacon whose `key` equals the number in the code.
public enum Provisioning {
    /// The text to encode in the QR code.
    public static func qrPayload(ssid: String, password: String, key: String) -> String {
        "\(ssid)/a/\(password)/a/\(key)"
    }

    /// A fresh key: 0...998 as plain decimal, the range the maker's app uses.
    public static func makeKey() -> String {
        String(Int.random(in: 0...998))
    }

    /// The unit needs a password of at least 8 characters (or an open network).
    public static func isAcceptablePassword(_ password: String) -> Bool {
        password.isEmpty || password.count >= 8
    }
}
