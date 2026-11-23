import Foundation
import DomeProtocol

/// A one-directional, ordered message queue with the close semantics of `RobotTransport`:
/// messages queued before the unit closes the socket are still delivered, then `next()`
/// throws on every call; when the client closes, a pending `next()` throws at once and
/// anything still queued is dropped.
final class DemoChannel: @unchecked Sendable {
    private enum End {
        case open
        case serverClosed(String)
        case clientClosed
    }

    private let lock = NSLock()
    private var queue: [TransportMessage] = []
    private var waiter: (id: Int, continuation: CheckedContinuation<TransportMessage, Error>)?
    private var cancelledBeforeArming: Set<Int> = []
    private var nextID = 0
    private var end = End.open
    /// When set, the oldest messages are dropped beyond this many (video: latest wins).
    private let limit: Int?

    init(limit: Int? = nil) { self.limit = limit }

    var isOpen: Bool { lock.withLock { if case .open = end { true } else { false } } }

    /// The error a sender sees when the unit has closed the socket, if it has.
    var serverClosedReason: String? {
        lock.withLock { if case .serverClosed(let r) = end { r } else { nil } }
    }

    func push(_ message: TransportMessage) {
        let handoff: CheckedContinuation<TransportMessage, Error>? = lock.withLock {
            guard case .open = end else { return nil }
            if let w = waiter {
                waiter = nil
                return w.continuation
            }
            queue.append(message)
            if let limit, queue.count > limit { queue.removeFirst(queue.count - limit) }
            return nil
        }
        handoff?.resume(returning: message)
    }

    func closeFromServer(reason: String) {
        let w: CheckedContinuation<TransportMessage, Error>? = lock.withLock {
            guard case .open = end else { return nil }
            end = .serverClosed(reason)
            let w = waiter
            waiter = nil
            return w?.continuation
        }
        w?.resume(throwing: TransportError.closed(reason: reason))
    }

    func closeFromClient() {
        let w: CheckedContinuation<TransportMessage, Error>? = lock.withLock {
            if case .clientClosed = end { return nil }
            end = .clientClosed
            queue.removeAll()
            let w = waiter
            waiter = nil
            return w?.continuation
        }
        w?.resume(throwing: TransportError.closed(reason: "closed by client"))
    }

    func next() async throws -> TransportMessage {
        try Task.checkCancellation()
        let id = lock.withLock { () -> Int in
            nextID += 1
            return nextID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TransportMessage, Error>) in
                lock.lock()
                if cancelledBeforeArming.remove(id) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                switch end {
                case .clientClosed:
                    lock.unlock()
                    continuation.resume(throwing: TransportError.notConnected)
                case .open, .serverClosed:
                    if !queue.isEmpty {
                        let m = queue.removeFirst()
                        lock.unlock()
                        continuation.resume(returning: m)
                    } else if case .serverClosed(let reason) = end {
                        lock.unlock()
                        continuation.resume(throwing: TransportError.closed(reason: reason))
                    } else if waiter != nil {
                        lock.unlock()
                        continuation.resume(throwing: TransportError.closed(reason: "receive called concurrently"))
                    } else {
                        waiter = (id, continuation)
                        lock.unlock()
                    }
                }
            }
        } onCancel: {
            lock.lock()
            if let w = waiter, w.id == id {
                waiter = nil
                lock.unlock()
                w.continuation.resume(throwing: CancellationError())
            } else {
                cancelledBeforeArming.insert(id)
                lock.unlock()
            }
        }
    }
}
