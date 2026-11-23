import Foundation
import Testing
import DomeProtocol
@testable import DomeDiscovery
#if canImport(Darwin)
import Darwin
#endif

// MARK: Scripted transport

enum FakeReply: Sendable {
    case text(String)
    case data(Data)
    /// The unit closes the socket.
    case close
}

enum ConnectMode: Sendable {
    case succeed, fail, hang
}

struct FakeError: Error {}

/// An in-memory transport whose replies are scripted by a responder closure.
actor FakeTransport: RobotTransport {
    let host: String
    let port: Int
    private let connectMode: ConnectMode
    private let responder: @Sendable (String) -> [FakeReply]
    private let onClose: @Sendable () -> Void
    private(set) var sent: [String] = []
    private(set) var isClosed = false
    private(set) var didConnect = false
    private var inbox: [TransportMessage] = []
    private var remoteClosed = false
    private var receiver: CheckedContinuation<TransportMessage, Error>?
    private var connectWaiter: CheckedContinuation<Void, Error>?

    init(host: String, port: Int, connect: ConnectMode,
         onClose: @escaping @Sendable () -> Void = {},
         responder: @escaping @Sendable (String) -> [FakeReply]) {
        self.host = host
        self.port = port
        self.connectMode = connect
        self.onClose = onClose
        self.responder = responder
    }

    func connect() async throws {
        guard !isClosed else { throw TransportError.closed(reason: "closed") }
        switch connectMode {
        case .succeed: didConnect = true
        case .fail: throw TransportError.connectTimedOut
        case .hang:
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                connectWaiter = c
            }
        }
    }

    func send(_ message: TransportMessage) async throws {
        guard didConnect, !isClosed else { throw TransportError.notConnected }
        guard case .text(let text) = message else { return }
        sent.append(text)
        for reply in responder(text) {
            switch reply {
            case .text(let t): push(.text(t))
            case .data(let d): push(.data(d))
            case .close: remoteClosed = true; wakeReceiverIfEnded()
            }
        }
    }

    private func push(_ message: TransportMessage) {
        if let receiver {
            self.receiver = nil
            receiver.resume(returning: message)
        } else {
            inbox.append(message)
        }
    }

    private func wakeReceiverIfEnded() {
        if inbox.isEmpty, let receiver {
            self.receiver = nil
            receiver.resume(throwing: TransportError.closed(reason: "remote closed"))
        }
    }

    func receive() async throws -> TransportMessage {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if isClosed || remoteClosed { throw TransportError.closed(reason: "closed") }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<TransportMessage, Error>) in
            receiver = c
        }
    }

    func ping() async throws {}

    func close() async {
        guard !isClosed else { return }
        isClosed = true
        onClose()
        receiver?.resume(throwing: TransportError.closed(reason: "closed"))
        receiver = nil
        connectWaiter?.resume(throwing: TransportError.closed(reason: "closed"))
        connectWaiter = nil
    }
}

/// Makes `FakeTransport`s from a script and records every one, with the clock time it was made.
final class FakeFactory: TransportFactory, @unchecked Sendable {
    struct Made: Sendable {
        let transport: FakeTransport
        let host: String
        let port: Int
        let at: Duration
    }

    private let lock = NSLock()
    private var made: [Made] = []
    private var closedCount = 0
    private var maxActive = 0
    private let now: @Sendable () -> Duration
    private let script: @Sendable (_ host: String, _ attempt: Int) -> (ConnectMode, @Sendable (String) -> [FakeReply])

    init(now: @escaping @Sendable () -> Duration = { .zero },
         script: @escaping @Sendable (_ host: String, _ attempt: Int) -> (ConnectMode, @Sendable (String) -> [FakeReply])) {
        self.now = now
        self.script = script
    }

    func makeTransport(host: String, port: Int) -> any RobotTransport {
        lock.lock()
        let attempt = made.filter { $0.host == host }.count
        lock.unlock()
        let (mode, responder) = script(host, attempt)
        let transport = FakeTransport(host: host, port: port, connect: mode, onClose: { [weak self] in
            self?.noteClosed()
        }, responder: responder)
        lock.lock()
        made.append(Made(transport: transport, host: host, port: port, at: now()))
        maxActive = max(maxActive, made.count - closedCount)
        lock.unlock()
        return transport
    }

    private func noteClosed() {
        lock.lock(); closedCount += 1; lock.unlock()
    }

    var all: [Made] { lock.lock(); defer { lock.unlock() }; return made }
    var hosts: [String] { all.map(\.host) }
    var count: Int { all.count }
    var closed: Int { lock.lock(); defer { lock.unlock() }; return closedCount }
    var maxConcurrent: Int { lock.lock(); defer { lock.unlock() }; return maxActive }

    func allClosed() async -> Bool {
        for m in all where !(await m.transport.isClosed) { return false }
        return true
    }
}

// MARK: Frames

func ginFrame(uuid: String?, name: String, apMode: Bool = false) -> String {
    var robot = "\"name\":\"\(name)\",\"ap_mode\":\(apMode),\"battery\":80"
    if let uuid { robot += ",\"uuid\":\"\(uuid)\"" }
    return "{\"cmd\":\"gin\",\"robot\":{\(robot)}}\n"
}

func reply(_ cmd: String, seq: Int?, code: Int, extra: String = "") -> String {
    var s = "{\"cmd\":\"\(cmd)\",\"resultCode\":\(code)"
    if let seq { s += ",\"seq\":\(seq)" }
    if !extra.isEmpty { s += "," + extra }
    return s + "}\n"
}

/// Parses a sent wire frame.
func sentObject(_ text: String) -> [String: JSONValue] {
    (try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))) ?? [:]
}

// MARK: Waiting

/// Polls `condition` until it holds, for at most `timeout` of real time.
func eventually(_ timeout: Duration = .seconds(3), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

/// Advances the manual clock in small steps until `done` holds (or `maxTotal` has passed on the clock).
func drive(_ clock: ManualClock, step: Duration = .milliseconds(500), maxTotal: Duration = .seconds(120),
           until done: @Sendable () async -> Bool) async {
    var total = Duration.zero
    while total <= maxTotal {
        if await done() { return }
        // Give the code under test a moment to reach its next sleep before moving time on.
        _ = await eventually(.milliseconds(20)) { clock.sleeperCount > 0 }
        try? await Task.sleep(for: .milliseconds(1))
        if await done() { return }
        await clock.advance(by: step)
        total += step
    }
}

/// Collects every value of a stream on a background task.
final class Collector<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<T>) {
        task = Task { [weak self] in
            for await item in stream {
                self?.append(item)
            }
        }
    }

    private func append(_ item: T) {
        lock.lock(); items.append(item); lock.unlock()
    }

    var values: [T] { lock.lock(); defer { lock.unlock() }; return items }
    var latest: T? { values.last }

    func cancel() { task?.cancel() }
    deinit { task?.cancel() }
}

/// Holds a task's result so a test can poll for it.
final class ResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    init(_ work: @escaping @Sendable () async throws -> T) {
        Task {
            let r: Result<T, Error>
            do { r = .success(try await work()) } catch { r = .failure(error) }
            self.store(r)
        }
    }

    private func store(_ r: Result<T, Error>) {
        lock.lock(); result = r; lock.unlock()
    }

    var value: Result<T, Error>? { lock.lock(); defer { lock.unlock() }; return result }
    var isDone: Bool { value != nil }

    var error: Error? {
        if case .failure(let e)? = value { return e }
        return nil
    }
}

// MARK: Fake sources

/// A scanner whose list the test sets.
final class FakeScanner: UnitScanner, @unchecked Sendable {
    let broadcaster = StateBroadcaster<[DiscoveredUnit]>([])
    func units() -> AsyncStream<[DiscoveredUnit]> { broadcaster.stream() }
    func send(_ units: [DiscoveredUnit]) { broadcaster.send(units) }
}

/// A beacon source the test pushes sightings into.
final class FakeBeaconSource: BeaconSource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<BeaconSighting>.Continuation] = [:]

    func sightings() -> AsyncStream<BeaconSighting> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.lock(); continuations[id] = continuation; lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock(); self.continuations[id] = nil; self.lock.unlock()
            }
        }
    }

    var subscriberCount: Int { lock.lock(); defer { lock.unlock() }; return continuations.count }

    func send(_ beacon: Beacon, sender: String? = nil) {
        lock.lock(); let targets = Array(continuations.values); lock.unlock()
        for c in targets { c.yield(BeaconSighting(beacon: beacon, senderHost: sender)) }
    }
}

func unit(_ uuid: String?, _ name: String, _ host: String, source: DiscoveredUnit.Source = .sweep,
          directMode: Bool = false, key: String? = nil) -> DiscoveredUnit {
    DiscoveredUnit(uuid: uuid, name: name, host: host, directMode: directMode, source: source, key: key)
}

// MARK: UDP

/// A UDP port on 127.0.0.1 that is free right now.
func freeUDPPort() -> Int {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
    _ = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    return Int(UInt16(bigEndian: addr.sin_port))
}

/// Sends one datagram to 127.0.0.1:`port`.
func sendDatagram(_ text: String, port: Int) {
    let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = UInt16(port).bigEndian
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { raw in
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

func beaconJSON(uuid: String, name: String, ip: String, apMode: Bool = false, key: String? = nil) -> String {
    var s = "{\"cmd\":\"updBroadcast\",\"uuid\":\"\(uuid)\",\"ap_mode\":\(apMode),\"name\":\"\(name)\",\"ip\":\"\(ip)\""
    if let key { s += ",\"key\":\"\(key)\"" }
    return s + "}"
}
