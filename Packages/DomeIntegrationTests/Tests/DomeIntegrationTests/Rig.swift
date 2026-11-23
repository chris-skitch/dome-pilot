import Foundation
import Testing
import DomeProtocol
import DomeSession
import DomeDemo
import DomeDiscovery

// MARK: - Counting factory

/// Passes every transport straight through to the DemoUnit, gates one chosen outgoing frame
/// (hold, fail or swallow) and tracks how many control sockets are open from the client side.
/// Connection attempts and authenticated sockets are counted by the unit itself
/// (`DemoUnit.controlConnectionAttempts()`, `authenticatedControlSockets()`,
/// `maxConcurrentAuthenticatedControlSockets()`).
final class CountingFactory: TransportFactory, @unchecked Sendable {
    let unit: DemoUnit
    private let lock = NSLock()
    private var _openControl = 0
    private var _maxOpenControl = 0

    init(unit: DemoUnit) { self.unit = unit }

    // MARK: Gate: hold, fail or swallow one matching outgoing frame

    enum GateAction: Sendable {
        /// Held in flight until `releaseHeld()` or until its transport is closed (then it throws).
        case hold
        /// Fails with a transport error; the unit never sees it.
        case fail
        /// Never completes, and close() does not release it either.
        case swallow
    }

    private var gate: (match: @Sendable (String) -> Bool, action: GateAction)?
    private var held: [CheckedContinuation<Void, Never>] = []
    private var swallowed: [CheckedContinuation<Void, Never>] = []

    func gateNext(_ action: GateAction, where match: @escaping @Sendable (String) -> Bool) {
        lock.withLock { gate = (match, action) }
    }
    var heldCount: Int { lock.withLock { held.count } }
    var swallowedCount: Int { lock.withLock { swallowed.count } }
    /// Lets swallowed sends carry on (their transports are closed by then, so they fail).
    /// Called at the end of a test so no continuation is left unresumed.
    func releaseSwallowed() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let s = swallowed
            swallowed = []
            return s
        }
        for c in all { c.resume() }
    }
    func releaseHeld() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let h = held
            held = []
            return h
        }
        for c in all { c.resume() }
    }
    fileprivate func takeGate(_ text: String) -> GateAction? {
        lock.withLock {
            guard let g = gate, g.match(text) else { return nil }
            gate = nil
            return g.action
        }
    }
    fileprivate func park(_ c: CheckedContinuation<Void, Never>, swallow: Bool) {
        lock.withLock { if swallow { swallowed.append(c) } else { held.append(c) } }
    }
    /// Releases held (not swallowed) sends; called when a transport closes.
    fileprivate func releaseOnClose() { releaseHeld() }

    func makeTransport(host: String, port: Int) -> any RobotTransport {
        CountingTransport(inner: unit.makeTransport(host: host, port: port),
                          isControl: port == ProtocolConstants.controlPort, owner: self)
    }

    private var _activeSends = 0
    /// Sends part-way through a transport right now, not counting held or swallowed ones.
    var activeSends: Int { lock.withLock { _activeSends } }
    fileprivate func sendBegan() { lock.withLock { _activeSends += 1 } }
    fileprivate func sendEnded() { lock.withLock { _activeSends -= 1 } }

    var openControl: Int { lock.withLock { _openControl } }
    /// The most control sockets that were open (connected and not yet ended) at once.
    var maxOpenControl: Int { lock.withLock { _maxOpenControl } }

    fileprivate func opened() {
        lock.withLock { _openControl += 1; _maxOpenControl = max(_maxOpenControl, _openControl) }
    }
    fileprivate func ended() {
        lock.withLock { _openControl -= 1 }
    }
}

final class CountingTransport: RobotTransport, @unchecked Sendable {
    private let inner: any RobotTransport
    private let isControl: Bool
    private let owner: CountingFactory
    private let lock = NSLock()
    private var open = false
    private var closedByClient = false

    init(inner: any RobotTransport, isControl: Bool, owner: CountingFactory) {
        self.inner = inner
        self.isControl = isControl
        self.owner = owner
    }

    func connect() async throws {
        try await inner.connect()
        if isControl {
            lock.withLock { open = true }
            owner.opened()
        }
    }

    func send(_ message: TransportMessage) async throws {
        if case .text(let text) = message, let action = owner.takeGate(text) {
            switch action {
            case .fail:
                throw TransportError.closed(reason: "injected send failure")
            case .hold:
                await withCheckedContinuation { owner.park($0, swallow: false) }
                if lock.withLock({ closedByClient }) { throw TransportError.notConnected }
            case .swallow:
                await withCheckedContinuation { owner.park($0, swallow: true) }
                if lock.withLock({ closedByClient }) { throw TransportError.notConnected }
            }
        }
        owner.sendBegan()
        defer { owner.sendEnded() }
        try await inner.send(message)
    }

    func receive() async throws -> TransportMessage {
        do {
            return try await inner.receive()
        } catch {
            markEnded()
            throw error
        }
    }

    func ping() async throws { try await inner.ping() }

    func close() async {
        lock.withLock { closedByClient = true }
        await inner.close()
        markEnded()
        owner.releaseOnClose()
    }

    private func markEnded() {
        guard isControl else { return }
        let was = lock.withLock { () -> Bool in
            let r = open
            open = false
            return r
        }
        if was { owner.ended() }
    }
}

// MARK: - Scanner stub

struct NoScanner: UnitScanner {
    func units() -> AsyncStream<[DiscoveredUnit]> {
        AsyncStream { c in c.yield([]) }
    }
}

// MARK: - Unit log helpers

struct UnitFrame: Sendable {
    let at: Duration
    let cmd: String
    let fields: [String: JSONValue]
    var power: Int? { fields["power"]?.intValue }
    var dir: Int? { fields["dir"]?.intValue }
    var mode: Int? { fields["mode"]?.intValue }
    var enable: Bool? { fields["enable"]?.boolValue }
    var short: String {
        switch cmd {
        case "move": "move:\(power ?? -1)"
        case "head-dir": "head-dir:\(dir ?? -9)"
        case "mode": "mode:\(mode ?? -1)"
        case "user_control": "user_control:\(enable == true ? 1 : 0)"
        case "play_sound": "play_sound:\(fields["sound_id"]?.intValue ?? -1)"
        default: cmd
        }
    }
}

extension DemoUnit {
    func frames() async -> [UnitFrame] {
        await commandLog().map { entry in
            let line = entry.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let fields = (try? JSONDecoder().decode([String: JSONValue].self, from: Data(line.utf8))) ?? [:]
            return UnitFrame(at: entry.at, cmd: entry.command, fields: fields)
        }
    }

    /// Wheels, dome or a travelling action: anything that makes the unit move.
    func isMoving() async -> Bool {
        let d = await isDriving()
        let h = await isDomeTurning()
        let a = await isTravellingInAction()
        return d || h || a
    }

    func motionSummary() async -> String {
        "driving=\(await isDriving()) dome=\(await isDomeTurning()) travelling=\(await isTravellingInAction()) actions=\(await currentActions())"
    }
}

// MARK: - Rig

/// A DemoUnit, a counting factory over it and a RobotSession, all on one ManualClock.
struct Rig {
    static let me = ClientIdentity(uuid: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", deviceName: "Integration phone")

    let clock: ManualClock
    let unit: DemoUnit
    let factory: CountingFactory
    let session: RobotSession

    init(paired: Bool = true, directMode: Bool = false) {
        let clock = ManualClock()
        self.clock = clock
        unit = DemoUnit(name: "Integration unit", clock: clock,
                        paired: paired ? [Self.me] : [], directMode: directMode)
        factory = CountingFactory(unit: unit)
        session = RobotSession(endpoint: UnitEndpoint(host: unit.beacon.ip), identity: Self.me,
                               transportFactory: factory, clock: clock)
    }

    var now: Duration { clock.now.offset }

    /// Lets runnable tasks run until the clock's sleepers and the unit's command log stop changing
    /// and no send is part-way through a transport. "Stopped changing" means for 6 checks in a row
    /// and for at least `quietPeriod` of real time, so a heavily loaded machine (slow scheduling)
    /// does not end the wait early.
    func settle() async {
        let wall = ContinuousClock()
        var last = (-1, -1, -1)
        var stable = 0
        var stableSince = wall.now
        for _ in 0..<3000 {
            for _ in 0..<10 { await Task.yield() }
            let current = (clock.sleeperCount, await unit.commandLog().count, factory.activeSends)
            if current == last, current.2 == 0 {
                stable += 1
                if stable >= 6, wall.now - stableSince >= Self.quietPeriod { return }
            } else {
                stable = 0
                last = current
                stableSince = wall.now
            }
            try? await Task.sleep(for: .microseconds(60))
        }
    }

    /// Minimum real time with nothing changing before `settle()` returns.
    static let quietPeriod: Duration = .milliseconds(2)

    /// Advances the clock in steps, settling after each; `each` runs after every step.
    func advance(_ total: Duration, step: Duration = .milliseconds(50),
                 each: (() async -> Void)? = nil) async {
        var left = total
        while left > .zero {
            let d = min(step, left)
            await clock.advance(by: d)
            await settle()
            if let each { await each() }
            left -= d
        }
    }

    /// Advances in steps until the condition holds; returns the clock time it took, nil if never.
    func advance(until condition: () async -> Bool, within limit: Duration,
                 step: Duration = .milliseconds(50)) async -> Duration? {
        let start = now
        if await condition() { return .zero }
        while now - start < limit {
            await clock.advance(by: step)
            await settle()
            if await condition() { return now - start }
        }
        return nil
    }

    /// Polls without moving the clock (for things that need only task scheduling).
    func waitUntil(_ what: String, _ condition: () async -> Bool,
                   sourceLocation: SourceLocation = #_sourceLocation) async {
        for i in 0..<3000 {
            if await condition() { return }
            await Task.yield()
            if i % 10 == 9 { try? await Task.sleep(for: .microseconds(300)) }
        }
        Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
    }

    func connect(sourceLocation: SourceLocation = #_sourceLocation) async {
        await session.start()
        let s = session
        let took = await advance(until: { s.connectionState == .connected }, within: .seconds(30))
        #expect(took != nil, "session did not connect: \(s.connectionState)", sourceLocation: sourceLocation)
        await settle()
    }
}
