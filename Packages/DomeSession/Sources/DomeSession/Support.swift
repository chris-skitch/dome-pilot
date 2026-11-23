import Foundation
import DomeProtocol

/// The injected clock, opened once so the session can work with absolute deadlines
/// (offsets from the moment the session was created). Absolute deadlines keep the
/// send loops on an exact cadence instead of drifting by the time each send takes.
struct SessionClock: Sendable {
    let now: @Sendable () -> Duration
    let sleepUntil: @Sendable (Duration) async throws -> Void

    init<C: Clock>(_ clock: C) where C.Duration == Duration {
        let origin = clock.now
        now = { origin.duration(to: clock.now) }
        sleepUntil = { offset in
            try await clock.sleep(until: origin.advanced(by: offset), tolerance: nil)
        }
    }
}

/// A wake-up signal for a send loop. `signal()` is synchronous and never blocks, so it can
/// be called from the nonisolated input setters. A signal with no waiter is remembered
/// once (`pending`) so it cannot be lost between a loop reading its input and suspending.
final class Waker: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextID = 0

    func signal() {
        lock.lock()
        if waiters.isEmpty {
            pending = true
            lock.unlock()
            return
        }
        let all = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        for c in all { c.resume() }
    }

    func reset() {
        lock.lock(); pending = false; lock.unlock()
    }

    /// Returns on the next signal (or a pending one), or when the task is cancelled.
    func wait() async {
        let id: Int = {
            lock.lock(); defer { lock.unlock() }
            nextID += 1
            return nextID
        }()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if pending {
                    pending = false
                    lock.unlock()
                    c.resume()
                } else if Task.isCancelled {
                    lock.unlock()
                    c.resume()
                } else {
                    waiters[id] = c
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let c = waiters.removeValue(forKey: id)
            lock.unlock()
            c?.resume()
        }
    }
}

/// Stick input with an arming latch (PROTOCOL.md safety rules 2a and 3).
///
/// Writers replace the value synchronously (latest value wins). `disarm()` makes a held
/// value inert until the input has passed through "released": after a stop or a
/// reconnect a still-held stick does not resume driving.
final class InputGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    private var armed = true
    private let isReleased: @Sendable (Value) -> Bool

    init(_ initial: Value, isReleased: @escaping @Sendable (Value) -> Bool) {
        value = initial
        self.isReleased = isReleased
    }

    /// Stores the value. Returns true when the effective state (armed and held) changed,
    /// meaning the send loop should wake now.
    func set(_ newValue: Value) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let before = armed && !isReleased(value)
        value = newValue
        if isReleased(newValue) { armed = true }
        let after = armed && !isReleased(value)
        return before != after
    }

    /// A held value stops counting until the input is released.
    func disarm() {
        lock.lock(); defer { lock.unlock() }
        armed = isReleased(value)
    }

    /// The value to act on, or nil when released or disarmed.
    func effective() -> Value? {
        lock.lock(); defer { lock.unlock() }
        return armed && !isReleased(value) ? value : nil
    }
}

struct DriveInput: Sendable, Equatable {
    var x: Double
    var y: Double
    static let released = DriveInput(x: 0, y: 0)

    var isReleased: Bool { DriveMath.move(x: x, y: y) == nil }
}

/// A one-shot result slot for a request awaiting its reply. The first fulfilment wins.
final class ReplyPromise: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<CommandResponse, Error>?
    private var continuation: CheckedContinuation<CommandResponse, Error>?

    func fulfill(_ r: Result<CommandResponse, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = r
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: r)
    }

    func value() async throws -> CommandResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<CommandResponse, Error>) in
                lock.lock()
                if let result {
                    lock.unlock()
                    c.resume(with: result)
                } else {
                    continuation = c
                    lock.unlock()
                }
            }
        } onCancel: {
            self.fulfill(.failure(CancellationError()))
        }
    }
}

/// Resumes a continuation exactly once, for racing a ping against its timeout.
typealias OnceFlag = OnceSlot<Bool>

/// Resumes a continuation exactly once with the first value offered, for racing work
/// against a deadline. A value offered before `arm` is kept and delivered on arming.
final class OnceSlot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var done = false
    private var earlyResult: Value?

    func arm(_ c: CheckedContinuation<Value, Never>) {
        lock.lock()
        if let early = earlyResult {
            lock.unlock()
            c.resume(returning: early)
            return
        }
        continuation = c
        lock.unlock()
    }

    func resume(_ value: Value) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        if let c = continuation {
            continuation = nil
            lock.unlock()
            c.resume(returning: value)
        } else {
            earlyResult = value
            lock.unlock()
        }
    }
}

/// A one-shot event any number of tasks can wait for. `fire()` is idempotent; a wait that
/// starts after the event fired returns at once.
final class OneShotEvent: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func fire() {
        lock.lock()
        guard !fired else { lock.unlock(); return }
        fired = true
        let all = waiters
        waiters = []
        lock.unlock()
        for c in all { c.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if fired {
                lock.unlock()
                c.resume()
            } else {
                waiters.append(c)
                lock.unlock()
            }
        }
    }
}

/// The diagnostics log: keeps the newest `capacity` entries and fans them out.
/// A new stream first replays the retained history, then follows live.
final class LogBook: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var entries: [SessionLogEntry] = []
    private var nextID = 1
    private var continuations: [UUID: AsyncStream<SessionLogEntry>.Continuation] = [:]

    init(capacity: Int) { self.capacity = capacity }

    func append(_ direction: SessionLogEntry.Direction, _ text: String) {
        lock.lock(); defer { lock.unlock() }
        let entry = SessionLogEntry(id: nextID, date: Date(), direction: direction, text: text)
        nextID += 1
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        for c in continuations.values { c.yield(entry) }
    }

    var snapshot: [SessionLogEntry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    func stream() -> AsyncStream<SessionLogEntry> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(capacity)) { continuation in
            lock.lock()
            for e in entries { continuation.yield(e) }
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.continuations[id] = nil
                self.lock.unlock()
            }
        }
    }
}

extension Duration {
    static func fromSeconds(_ s: Double) -> Duration {
        .milliseconds(Int((s * 1000).rounded()))
    }
}
