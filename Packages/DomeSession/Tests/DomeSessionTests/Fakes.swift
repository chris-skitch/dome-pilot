import Foundation
import Testing
import DomeProtocol
@testable import DomeSession

/// A frame the session sent, stamped with the manual clock's time.
struct SentFrame: Sendable {
    let transport: Int
    let time: Duration
    let text: String
    let fields: [String: JSONValue]

    var cmd: String { fields["cmd"]?.stringValue ?? "" }
    var seq: Int? { fields["seq"]?.intValue }
    var hasSeq: Bool { fields["seq"] != nil }
    var power: Int? { fields["power"]?.intValue }
    var angle: Int? { fields["angle"]?.intValue }
    var dir: Int? { fields["dir"]?.intValue }
    var mode: Int? { fields["mode"]?.intValue }
    var enable: Bool? { fields["enable"]?.boolValue }
    var isDrive: Bool { cmd == "move" || cmd == "head-dir" }
    var ms: Int { Int(time.components.seconds) * 1000 + Int(time.components.attoseconds / 1_000_000_000_000_000) }
}

enum PingMode: Sendable { case succeed, fail, hang }

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&_value); lock.unlock() }
}

/// Scripted transport factory. Records everything, auto-answers grantAccess.
final class FakeFactory: TransportFactory, @unchecked Sendable {
    let clock: ManualClock
    private let lock = NSLock()
    private var _frames: [SentFrame] = []
    private var _transports: [FakeTransport] = []

    // Behaviour knobs (read when needed).
    private var _grantCode = 0
    private var _grantRobot: [String: JSONValue] = ["timestamp": .int(1000), "projector": .int(0), "battery": .int(80)]
    private var _connectFails = false
    private var _pingMode: PingMode = .succeed
    private var _answerGrant = true
    private var _holdMatch: (@Sendable (String) -> Bool)?
    private var _failMatch: (@Sendable (String) -> Bool)?
    private var _swallowMatch: (@Sendable (String) -> Bool)?
    private var _swallowed: [CheckedContinuation<Void, Never>] = []
    private var _maxOpen = 0

    init(clock: ManualClock) { self.clock = clock }

    // Gated send: holds or fails one matching outgoing frame (like the reviewer's gated transport).

    /// The next sent frame whose text matches is held in flight until `releaseHeldSend()`
    /// or until its transport is closed (then the send throws).
    func holdNextSend(where match: @escaping @Sendable (String) -> Bool) { locked { _holdMatch = match } }
    /// The next sent frame whose text matches fails with a transport error and is not recorded.
    func failNextSend(where match: @escaping @Sendable (String) -> Bool) { locked { _failMatch = match } }
    var isHoldingSend: Bool { transports.contains { $0.isHoldingSend } }
    func releaseHeldSend() { for t in transports { t.releaseHeldSend() } }

    func takeHold(_ text: String) -> Bool {
        locked {
            guard let m = _holdMatch, m(text) else { return false }
            _holdMatch = nil
            return true
        }
    }

    /// The next sent frame whose text matches never completes: closing its transport does not
    /// release it either (RobotTransport promises that only for receive()). It is not recorded.
    /// `releaseSwallowedSends()` lets it carry on (it then fails, as its transport is closed).
    func swallowNextSend(where match: @escaping @Sendable (String) -> Bool) { locked { _swallowMatch = match } }
    var swallowedCount: Int { locked { _swallowed.count } }
    func releaseSwallowedSends() {
        let all = locked { () -> [CheckedContinuation<Void, Never>] in
            let s = _swallowed
            _swallowed = []
            return s
        }
        for c in all { c.resume() }
    }

    func takeSwallow(_ text: String) -> Bool {
        locked {
            guard let m = _swallowMatch, m(text) else { return false }
            _swallowMatch = nil
            return true
        }
    }

    func park(_ c: CheckedContinuation<Void, Never>) { locked { _swallowed.append(c) } }

    func takeFail(_ text: String) -> Bool {
        locked {
            guard let m = _failMatch, m(text) else { return false }
            _failMatch = nil
            return true
        }
    }

    /// The most control sockets that were open at the same time.
    var maxOpenTransports: Int { locked { _maxOpen } }
    var openTransports: Int { transports.filter(\.isOpen).count }

    func noteConnected() {
        let open = openTransports
        locked { _maxOpen = max(_maxOpen, open) }
    }

    var grantCode: Int { get { locked { _grantCode } } set { locked { _grantCode = newValue } } }
    var grantRobot: [String: JSONValue] { get { locked { _grantRobot } } set { locked { _grantRobot = newValue } } }
    var connectFails: Bool { get { locked { _connectFails } } set { locked { _connectFails = newValue } } }
    var pingMode: PingMode { get { locked { _pingMode } } set { locked { _pingMode = newValue } } }
    var answerGrant: Bool { get { locked { _answerGrant } } set { locked { _answerGrant = newValue } } }

    private func locked<R>(_ f: () -> R) -> R { lock.lock(); defer { lock.unlock() }; return f() }

    func makeTransport(host: String, port: Int) -> any RobotTransport {
        locked {
            let t = FakeTransport(index: _transports.count, host: host, port: port, factory: self)
            _transports.append(t)
            return t
        }
    }

    func record(_ transport: Int, _ text: String) {
        let fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))) ?? [:]
        let frame = SentFrame(transport: transport, time: clock.now.offset, text: text, fields: fields)
        locked { _frames.append(frame) }
    }

    var frames: [SentFrame] { locked { _frames } }
    var frameCount: Int { locked { _frames.count } }
    var transports: [FakeTransport] { locked { _transports } }
    var transportCount: Int { locked { _transports.count } }
    var current: FakeTransport { locked { _transports.last! } }

    func frames(on transport: Int) -> [SentFrame] { frames.filter { $0.transport == transport } }
    func frames(after count: Int) -> [SentFrame] { Array(frames.dropFirst(count)) }
}

final class FakeTransport: RobotTransport, @unchecked Sendable {
    let index: Int
    let host: String
    let port: Int
    private weak var factory: FakeFactory?
    private let lock = NSLock()
    private var inbound: [TransportMessage] = []
    private var receiver: CheckedContinuation<TransportMessage, Error>?
    private var closed = false
    private var closeAfterDrain = false
    private var connected = false
    private var activeReceives = 0
    private(set) var maxConcurrentReceives = 0
    private var activePings = 0
    private var _maxConcurrentPings = 0
    private var _pingsStarted = 0
    private var hangingPings: [CheckedContinuation<Void, Error>] = []
    private var heldSend: CheckedContinuation<Void, Never>?

    init(index: Int, host: String, port: Int, factory: FakeFactory) {
        self.index = index
        self.host = host
        self.port = port
        self.factory = factory
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }
    var isOpen: Bool { lock.withLock { connected && !closed } }
    var isHoldingSend: Bool { lock.withLock { heldSend != nil } }

    func releaseHeldSend() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let c = heldSend
            heldSend = nil
            return c
        }
        c?.resume()
    }
    var maxConcurrentPings: Int { lock.lock(); defer { lock.unlock() }; return _maxConcurrentPings }
    var pingsStarted: Int { lock.lock(); defer { lock.unlock() }; return _pingsStarted }

    func connect() async throws {
        if factory?.connectFails == true { throw TransportError.closed(reason: "refused") }
        let ok = lock.withLock { () -> Bool in
            if closed { return false }
            connected = true
            return true
        }
        if !ok { throw TransportError.notConnected }
        factory?.noteConnected()
    }

    func send(_ message: TransportMessage) async throws {
        guard isOpen else { throw TransportError.notConnected }
        guard case .text(let text) = message, let factory else { return }
        let line = text.trimmingCharacters(in: .newlines)
        if factory.takeSwallow(line) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in factory.park(c) }
            throw TransportError.notConnected
        }
        if factory.takeHold(line) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                if closed {
                    lock.unlock()
                    c.resume()
                } else {
                    heldSend = c
                    lock.unlock()
                }
            }
        }
        if factory.takeFail(line) { throw TransportError.closed(reason: "injected send failure") }
        guard isOpen else { throw TransportError.notConnected }
        factory.record(index, line)
        let fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(line.utf8))) ?? [:]
        if fields["cmd"]?.stringValue == "grantAccess", factory.answerGrant {
            let seq = fields["seq"]?.intValue ?? 0
            let code = factory.grantCode
            var reply: [String: JSONValue] = ["cmd": .string("grantAccess"), "seq": .int(seq), "resultCode": .int(code)]
            if code == 0 { reply["robot"] = .object(factory.grantRobot) }
            push(json: reply)
            if code == 401 { closeFromUnit(afterDrain: true) }
        }
    }

    func receive() async throws -> TransportMessage {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<TransportMessage, Error>) in
            lock.lock()
            activeReceives += 1
            maxConcurrentReceives = max(maxConcurrentReceives, activeReceives)
            if !inbound.isEmpty {
                let m = inbound.removeFirst()
                activeReceives -= 1
                lock.unlock()
                c.resume(returning: m)
            } else if closed || closeAfterDrain {
                activeReceives -= 1
                closed = true
                lock.unlock()
                c.resume(throwing: TransportError.closed(reason: "closed"))
            } else {
                receiver = c
                lock.unlock()
            }
        }
    }

    func ping() async throws {
        let mode = factory?.pingMode ?? .succeed
        let isClosed = lock.withLock { () -> Bool in
            activePings += 1
            _pingsStarted += 1
            _maxConcurrentPings = max(_maxConcurrentPings, activePings)
            return closed
        }
        defer { lock.withLock { activePings -= 1 } }
        if isClosed { throw TransportError.notConnected }
        switch mode {
        case .succeed: return
        case .fail: throw TransportError.pingTimedOut
        case .hang:
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if closed { lock.unlock(); c.resume(throwing: TransportError.notConnected); return }
                hangingPings.append(c)
                lock.unlock()
            }
        }
    }

    func close() async { closeFromUnit(afterDrain: false) }

    /// Simulates the unit (or the network) closing the socket.
    func closeFromUnit(afterDrain: Bool = false) {
        lock.lock()
        var r: CheckedContinuation<TransportMessage, Error>?
        if afterDrain && !inbound.isEmpty {
            closeAfterDrain = true
        } else {
            closed = true
            r = receiver
            receiver = nil
            if r != nil { activeReceives -= 1 }
        }
        let pings = hangingPings
        if !afterDrain { hangingPings.removeAll() }
        let held = afterDrain ? nil : heldSend
        if !afterDrain { heldSend = nil }
        lock.unlock()
        held?.resume()
        r?.resume(throwing: TransportError.closed(reason: "closed"))
        if !afterDrain { for p in pings { p.resume(throwing: TransportError.notConnected) } }
    }

    func push(json: [String: JSONValue]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: (try? encoder.encode(json)) ?? Data(), as: UTF8.self) + "\n"
        push(text: text)
    }

    func push(text: String) {
        lock.lock()
        if let r = receiver {
            receiver = nil
            activeReceives -= 1
            lock.unlock()
            r.resume(returning: .text(text))
        } else {
            inbound.append(.text(text))
            lock.unlock()
        }
    }
}

/// One session wired to a fake factory and a manual clock.
struct Harness {
    let clock = ManualClock()
    let factory: FakeFactory
    let session: RobotSession
    static let identity = ClientIdentity(uuid: "11111111-2222-3333-4444-555555555555", deviceName: "Test phone")

    init(configure: (FakeFactory) -> Void = { _ in }) {
        factory = FakeFactory(clock: clock)
        configure(factory)
        session = RobotSession(endpoint: UnitEndpoint(host: "10.0.0.50"), identity: Self.identity,
                               transportFactory: factory, clock: clock)
    }

    /// Lets every runnable task run until the clock's sleepers and the frame log stop changing.
    /// Used after an input or state change; uses tiny real sleeps so tasks on other threads progress.
    func quiesce() async {
        var last = (-1, -1)
        var stable = 0
        for _ in 0..<2000 {
            for _ in 0..<10 { await Task.yield() }
            let now = (clock.sleeperCount, factory.frameCount)
            if now == last {
                stable += 1
                if stable >= 5 { return }
            } else {
                stable = 0
                last = now
            }
            try? await Task.sleep(for: .microseconds(50))
        }
    }

    /// Advances the manual clock in steps. In steady state every task woken by a step goes
    /// back to sleep on the clock, so after each step we wait until the number of sleepers is
    /// back to what it was (bounded, for steps where a sleeper legitimately ends).
    func advance(by total: Duration, step: Duration = .milliseconds(50)) async {
        var left = total
        while left > .zero {
            let d = min(step, left)
            let sleepers = clock.sleeperCount
            await clock.advance(by: d)
            var settled = false
            for i in 0..<400 {
                if clock.sleeperCount >= sleepers { settled = true; break }
                await Task.yield()
                if i % 8 == 7 { try? await Task.sleep(for: .microseconds(20)) }
            }
            if !settled { await quiesce() }
            left -= d
        }
    }

    /// A short settle with a tiny real sleep, as in the reviewer's proof harness.
    func settle() async {
        for _ in 0..<200 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// Like `waitUntil`, but returns false instead of recording an issue.
    func poll(_ condition: @Sendable () -> Bool) async -> Bool {
        for i in 0..<4000 {
            if condition() { return true }
            await Task.yield()
            if i % 20 == 19 { try? await Task.sleep(for: .microseconds(500)) }
        }
        return false
    }

    func waitUntil(_ what: String = "condition", _ condition: @Sendable () -> Bool,
                   sourceLocation: SourceLocation = #_sourceLocation) async {
        for i in 0..<4000 {
            if condition() { return }
            await Task.yield()
            if i % 20 == 19 { try? await Task.sleep(for: .microseconds(500)) }
        }
        Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    /// Waits for the first reconnect state and for the backoff timer to be armed on the clock.
    func waitReconnecting(sourceLocation: SourceLocation = #_sourceLocation) async {
        let s = session
        let c = clock
        await waitUntil("reconnecting", { s.connectionState == .reconnecting(attempt: 1) }, sourceLocation: sourceLocation)
        await waitUntil("backoff timer", { c.sleeperCount >= 1 }, sourceLocation: sourceLocation)
        await quiesce()
    }

    func connect() async {
        await session.start()
        let s = session
        await waitUntil("connected") { s.connectionState == .connected }
        await quiesce()
    }

    var moves: [SentFrame] { factory.frames.filter { $0.cmd == "move" } }
    var heads: [SentFrame] { factory.frames.filter { $0.cmd == "head-dir" } }
}

extension SentFrame {
    /// "cmd:value" for compact assertions, e.g. "move:0", "mode:9", "user_control:1".
    var short: String {
        let value = power ?? dir ?? mode ?? fields["sound_id"]?.intValue
            ?? (enable == true ? 1 : (enable == false ? 0 : -9))
        return "\(cmd):\(value)"
    }
}

extension Array where Element == SentFrame {
    var short: [String] { map(\.short) }
}
