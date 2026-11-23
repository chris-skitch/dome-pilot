import Foundation
import DomeProtocol

/// The unit's side of one open socket. Everything the unit sends goes through `enqueue`,
/// which keeps order even when `slowReplies` delays some messages.
final class DemoConnection: @unchecked Sendable {
    enum Kind: Sendable { case control, camera, unreachable }

    private enum Action {
        case message(TransportMessage)
        case close(String)
    }

    let id: Int
    let kind: Kind
    let host: String
    let channel: DemoChannel
    private let timebase: Timebase

    // Guarded by the owning DemoCore's lock.
    var authenticated = false
    var clientUUID: String?
    var attached = false

    private let outboxLock = NSLock()
    private var outbox: [(deadline: Duration, action: Action)] = []
    private var lastDeadline: Duration = .zero
    private var pumpActive = false
    private var pump: Task<Void, Never>?
    private var dead = false

    init(id: Int, kind: Kind, host: String, timebase: Timebase) {
        self.id = id
        self.kind = kind
        self.host = host
        self.timebase = timebase
        self.channel = DemoChannel(limit: kind == .camera ? 100 : nil)
    }

    /// Sends `message` to the client, after `delay` if given.
    func deliver(_ message: TransportMessage, delay: Duration = .zero) {
        enqueue(.message(message), delay: delay)
    }

    /// The unit closes the socket once everything queued before has been delivered.
    func closeFromUnit(reason: String) {
        enqueue(.close(reason), delay: .zero)
    }

    /// The client closed: pending delayed messages are discarded.
    func abort() {
        let task: Task<Void, Never>? = outboxLock.withLock {
            dead = true
            outbox.removeAll()
            return pump
        }
        task?.cancel()
    }

    private func enqueue(_ action: Action, delay: Duration) {
        outboxLock.lock()
        if dead {
            outboxLock.unlock()
            return
        }
        if outbox.isEmpty && !pumpActive && delay == .zero {
            apply(action)
            outboxLock.unlock()
            return
        }
        let deadline = max(timebase.now() + delay, lastDeadline)
        lastDeadline = deadline
        outbox.append((deadline, action))
        if !pumpActive {
            pumpActive = true
            pump = Task { await self.runPump() }
        }
        outboxLock.unlock()
    }

    /// Caller holds `outboxLock`.
    private func apply(_ action: Action) {
        switch action {
        case .message(let m): channel.push(m)
        case .close(let reason): channel.closeFromServer(reason: reason)
        }
    }

    private func nextDeadline() -> Duration? {
        outboxLock.withLock {
            if !dead, let first = outbox.first { return first.deadline }
            pumpActive = false
            return nil
        }
    }

    private func releaseFirst() -> Bool {
        outboxLock.withLock {
            guard !dead, !outbox.isEmpty else {
                pumpActive = false
                return false
            }
            apply(outbox.removeFirst().action)
            return true
        }
    }

    private func pumpStopped() {
        outboxLock.withLock { pumpActive = false }
    }

    private func runPump() async {
        while let deadline = nextDeadline() {
            do { try await timebase.sleepUntil(deadline) } catch {
                pumpStopped()
                return
            }
            if !releaseFirst() { return }
        }
    }
}

/// The in-memory `RobotTransport` the app and other modules' tests talk to.
final class DemoTransport: RobotTransport, @unchecked Sendable {
    private enum Phase { case fresh, connected, closed }

    private let core: DemoCore
    private let connection: DemoConnection
    private let lock = NSLock()
    private var phase = Phase.fresh

    init(core: DemoCore, connection: DemoConnection) {
        self.core = core
        self.connection = connection
    }

    func connect() async throws {
        let current = lock.withLock { phase }
        switch current {
        case .closed: throw TransportError.closed(reason: "transport already closed")
        case .connected: return
        case .fresh: break
        }
        try core.attach(connection)
        let closedMeanwhile = lock.withLock { () -> Bool in
            if phase == .closed { return true }
            phase = .connected
            return false
        }
        if closedMeanwhile { core.detach(connection) }
    }

    func send(_ message: TransportMessage) async throws {
        guard lock.withLock({ phase }) == .connected else { throw TransportError.notConnected }
        if let reason = connection.channel.serverClosedReason { throw TransportError.closed(reason: reason) }
        core.received(message, from: connection)
    }

    func receive() async throws -> TransportMessage {
        let current = lock.withLock { phase }
        switch current {
        case .fresh, .closed: throw TransportError.notConnected
        case .connected: return try await connection.channel.next()
        }
    }

    func ping() async throws {
        guard lock.withLock({ phase }) == .connected else { throw TransportError.notConnected }
        if let reason = connection.channel.serverClosedReason { throw TransportError.closed(reason: reason) }
        let delay = core.pongDelay()
        if delay > .zero { try await core.timebase.sleepUntil(core.timebase.now() + delay) }
        guard lock.withLock({ phase }) == .connected else { throw TransportError.notConnected }
        if let reason = connection.channel.serverClosedReason { throw TransportError.closed(reason: reason) }
    }

    func close() async {
        let already = lock.withLock { () -> Bool in
            if phase == .closed { return true }
            phase = .closed
            return false
        }
        if already { return }
        connection.channel.closeFromClient()
        connection.abort()
        core.detach(connection)
    }
}
