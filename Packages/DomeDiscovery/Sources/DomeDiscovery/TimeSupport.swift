import Foundation

/// A type-erased view of an injected `Clock<Duration>`: elapsed time since creation and a
/// sleep. Lets non-generic types store any clock (including `ManualClock`) and compare times.
struct TimeSource: Sendable {
    let elapsed: @Sendable () -> Duration
    let sleep: @Sendable (Duration) async throws -> Void

    init(_ clock: any Clock<Duration>) {
        self = Self.make(clock)
    }

    private init(elapsed: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.elapsed = elapsed
        self.sleep = sleep
    }

    private static func make(_ clock: some Clock<Duration>) -> TimeSource {
        let start = clock.now
        return TimeSource(elapsed: { start.duration(to: clock.now) },
                          sleep: { duration in try await clock.sleep(for: duration) })
    }
}

/// Resumes one continuation exactly once, whichever caller gets there first. A result that
/// arrives before the continuation is armed is kept and delivered on arming.
final class OnceGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var done = false

    func arm(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            self.early = nil
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// Returns true if this call delivered the result.
    @discardableResult
    func resume(_ result: Result<T, Error>) -> Bool {
        lock.lock()
        guard !done else { lock.unlock(); return false }
        done = true
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        } else {
            early = result
            lock.unlock()
        }
        return true
    }
}

/// Runs `operation` against a deadline on `time`. Returns its value, rethrows its error, or
/// returns nil when the deadline passes first; in that case `onTimeout` runs (typically
/// closing a transport so the abandoned operation ends promptly).
///
/// The caller does not wait for the losing side: a transport call that ignores
/// cancellation cannot hold the caller past the deadline.
func withDeadline<T: Sendable>(
    _ timeout: Duration,
    on time: TimeSource,
    onTimeout: @escaping @Sendable () async -> Void = {},
    operation: @escaping @Sendable () async throws -> T
) async throws -> T? {
    let gate = OnceGate<T?>()
    let work = Task {
        do { gate.resume(.success(try await operation())) } catch { gate.resume(.failure(error)) }
    }
    let timer = Task {
        do { try await time.sleep(timeout) } catch { return }
        if gate.resume(.success(nil)) { await onTimeout() }
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T?, Error>) in
            gate.arm(continuation)
        }
    } onCancel: {
        gate.resume(.failure(CancellationError()))
    }
}

/// A lock-protected value shared between tasks.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock(); value = newValue; lock.unlock()
    }

    @discardableResult
    func update<R>(_ change: (inout Value) -> R) -> R {
        lock.lock(); defer { lock.unlock() }
        return change(&value)
    }
}
