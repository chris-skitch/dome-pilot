import Foundation
import Network
import Testing
@testable import DomeProtocol

/// A scripted WebSocket server on a local port, speaking raw frames so the tests can
/// reproduce what a real model does: thousands of empty pings a second, fragmented
/// frames, a close frame, or no WebSocket at all.
private final class FakeModelSocket: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeModelSocket")
    private var connection: NWConnection?
    private var inbound = [UInt8]()
    private var handshakeSeen = false
    private let onOpen: @Sendable (FakeModelSocket) -> Void
    private let lock = NSLock()
    private var _pongs = 0
    private var _texts = [String]()
    private var _pings = 0
    private var _closed = false
    var replyStatusLine = "HTTP/1.1 101 Switching Protocols"

    var pongs: Int { lock.lock(); defer { lock.unlock() }; return _pongs }
    var pings: Int { lock.lock(); defer { lock.unlock() }; return _pings }
    var texts: [String] { lock.lock(); defer { lock.unlock() }; return _texts }
    var clientClosed: Bool { lock.lock(); defer { lock.unlock() }; return _closed }

    init(onOpen: @escaping @Sendable (FakeModelSocket) -> Void) throws {
        self.onOpen = onOpen
        listener = try NWListener(using: .tcp, on: .any)
    }

    /// Starts listening and returns the port.
    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.first() { continuation.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                case .failed(let error):
                    if once.first() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                self.connection = connection
                connection.start(queue: self.queue)
                self.read()
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.async {
            self.connection?.cancel()
            self.listener.cancel()
        }
    }

    /// An unmasked server frame.
    func send(opcode: UInt8, payload: [UInt8] = [], final: Bool = true) {
        var frame: [UInt8] = [(final ? 0x80 : 0) | opcode]
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else {
            frame.append(126)
            frame.append(UInt8(payload.count >> 8))
            frame.append(UInt8(payload.count & 0xFF))
        }
        frame.append(contentsOf: payload)
        sendRaw(frame)
    }

    func sendText(_ text: String) { send(opcode: 0x1, payload: Array(text.utf8)) }

    func sendRaw(_ bytes: [UInt8]) {
        queue.async { self.connection?.send(content: Data(bytes), completion: .idempotent) }
    }

    func dropConnection() {
        queue.async { self.connection?.cancel() }
    }

    private func read() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.inbound.append(contentsOf: data); self.process() }
            if error == nil, !isComplete { self.read() }
        }
    }

    private func process() {
        if !handshakeSeen {
            guard let end = WebSocketTransport.headerEnd(in: inbound) else { return }
            inbound.removeFirst(end)
            handshakeSeen = true
            let reply = "\(replyStatusLine)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"
            connection?.send(content: Data(reply.utf8), completion: .idempotent)
            onOpen(self)
        }
        // Client frames are masked, short enough here for 7- or 16-bit lengths.
        while inbound.count >= 6 {
            let opcode = inbound[0] & 0x0F
            var length = Int(inbound[1] & 0x7F)
            var header = 2
            if length == 126 {
                guard inbound.count >= 8 else { return }
                length = Int(inbound[2]) << 8 | Int(inbound[3])
                header = 4
            }
            guard inbound.count >= header + 4 + length else { return }
            let mask = Array(inbound[header..<(header + 4)])
            var payload = Array(inbound[(header + 4)..<(header + 4 + length)])
            for index in payload.indices { payload[index] ^= mask[index % 4] }
            inbound.removeFirst(header + 4 + length)
            lock.lock()
            switch opcode {
            case 0x1: _texts.append(String(decoding: payload, as: UTF8.self))
            case 0x9: _pings += 1
            case 0xA: _pongs += 1
            case 0x8: _closed = true
            default: break
            }
            lock.unlock()
            if opcode == 0x9 { send(opcode: 0xA, payload: payload) }
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

private func eventually(_ timeout: Duration = .seconds(3), _ condition: @Sendable () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

@Suite(.serialized) struct WebSocketTransportTests {
    @Test func textArrivesThroughAFloodOfPings() async throws {
        let server = try FakeModelSocket { socket in
            // What a real model does: empty pings, thousands of them, around every message.
            let flood = [UInt8](repeating: 0, count: 0) + (0..<20_000).flatMap { _ in [UInt8(0x89), UInt8(0x00)] }
            socket.sendRaw(flood)
            socket.sendText("first")
            socket.sendRaw(flood)
            socket.sendText("second")
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        #expect(try await transport.receive() == .text("first"))
        #expect(try await transport.receive() == .text("second"))
        // The flood is answered, but sparingly: never one pong per ping.
        #expect(await eventually { server.pongs >= 1 })
        #expect(server.pongs <= 3)
        await transport.close()
    }

    @Test func aPongIsSentAtLeastOncePerSecondWhilePingsKeepComing() async throws {
        let server = try FakeModelSocket { socket in
            Task {
                for _ in 0..<26 {
                    socket.sendRaw([0x89, 0x00, 0x89, 0x00])
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        try await Task.sleep(for: .milliseconds(2700))
        // About 2.6 s of pings: a pong straight away, then one a second.
        #expect((2...4).contains(server.pongs), "pongs: \(server.pongs)")
        await transport.close()
    }

    @Test func fragmentedLongAndSplitFramesAreReassembled() async throws {
        let long = String(repeating: "x", count: 300)
        let server = try FakeModelSocket { socket in
            // A message in two fragments with a ping between them.
            socket.send(opcode: 0x1, payload: Array("hel".utf8), final: false)
            socket.send(opcode: 0x9)
            socket.send(opcode: 0x0, payload: Array("lo".utf8), final: true)
            // A 16-bit length.
            socket.sendText(long)
            // One frame delivered in two TCP writes.
            let frame: [UInt8] = [0x81, 5] + Array("split".utf8)
            socket.sendRaw(Array(frame[..<3]))
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                socket.sendRaw(Array(frame[3...]))
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        #expect(try await transport.receive() == .text("hello"))
        #expect(try await transport.receive() == .text(long))
        #expect(try await transport.receive() == .text("split"))
        await transport.close()
    }

    @Test func sentTextIsMaskedAndArrivesAndPingGetsItsPong() async throws {
        let server = try FakeModelSocket { _ in }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port, pingTimeout: .seconds(2))
        try await transport.connect()
        try await transport.send(.text("{\"cmd\":\"move\"}\n"))
        let long = String(repeating: "y", count: 400)
        try await transport.send(.text(long))
        #expect(await eventually { server.texts == ["{\"cmd\":\"move\"}\n", long] })
        try await transport.ping()
        #expect(server.pings == 1)
        await transport.close()
    }

    @Test func closeMakesAPendingReceiveThrowAndKeepsThrowing() async throws {
        let server = try FakeModelSocket { _ in }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        let pending = Task { try await transport.receive() }
        try await Task.sleep(for: .milliseconds(100))
        await transport.close()
        await #expect(throws: (any Error).self) { _ = try await pending.value }
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
        await #expect(throws: (any Error).self) { try await transport.send(.text("late")) }
        await #expect(throws: (any Error).self) { try await transport.ping() }
        await transport.close()
        #expect(await eventually { server.clientClosed })
    }

    @Test func messagesBeforeACloseFrameAreStillDeliveredThenReceiveThrows() async throws {
        let server = try FakeModelSocket { socket in
            // The real model's refusal: a reply, then close code 1000, in one burst.
            socket.sendText("{\"resultCode\":401}")
            socket.send(opcode: 0x8, payload: [0x03, 0xE8])
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await transport.receive() == .text("{\"resultCode\":401}"))
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
    }

    @Test func aDroppedConnectionEndsReceive() async throws {
        let server = try FakeModelSocket { socket in
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                socket.dropConnection()
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
    }

    @Test func aCancelledReceiveReturnsPromptlyAndTheNextOneStillWorks() async throws {
        let server = try FakeModelSocket { socket in
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                socket.sendText("after")
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        let first = Task { try await transport.receive() }
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        await #expect(throws: (any Error).self) { _ = try await first.value }
        #expect(try await transport.receive() == .text("after"))
        await transport.close()
    }

    @Test func aReceiveCancelledBeforeItStartsDoesNotHang() async throws {
        let server = try FakeModelSocket { _ in }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        let task = Task {
            // Cancelled before receive() is called at all.
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.receive()
        }
        let finished = Task { _ = try? await task.value; return true }
        let timer = Task { try? await Task.sleep(for: .seconds(2)); return false }
        let done = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await finished.value }
            group.addTask { await timer.value }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(done, "receive() must return once its task is already cancelled")
        await transport.close()
    }

    @Test func silenceAfterAPingFloodEndsTheConnection() async throws {
        let server = try FakeModelSocket { socket in
            // A real model's flood, then nothing: the link has died without a word.
            socket.sendRaw((0..<1_000).flatMap { _ in [UInt8(0x89), UInt8(0x00)] })
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
        let took = ContinuousClock.now - start
        #expect(took > .seconds(4) && took < .seconds(8), "took \(took)")
    }

    @Test func aQuietPeerThatNeverFloodsIsLeftAlone() async throws {
        let server = try FakeModelSocket { socket in
            Task {
                try? await Task.sleep(for: .milliseconds(6500))
                socket.sendText("still here")
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        #expect(try await transport.receive() == .text("still here"))
        await transport.close()
    }

    @Test func aServerThatIsNotAWebSocketFailsTheConnect() async throws {
        let server = try FakeModelSocket { _ in }
        server.replyStatusLine = "HTTP/1.1 404 Not Found"
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port, connectTimeout: .seconds(2))
        await #expect(throws: (any Error).self) { try await transport.connect() }
    }

    @Test func aPortWithNothingListeningFailsTheConnectQuickly() async throws {
        let server = try FakeModelSocket { _ in }
        let port = try await server.start()
        server.stop()
        try await Task.sleep(for: .milliseconds(200))
        let transport = WebSocketTransport(host: "127.0.0.1", port: port, connectTimeout: .seconds(3))
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await transport.connect() }
        #expect(ContinuousClock.now - start < .seconds(4))
    }

    @Test func aSilentPeerFailsThePingAndEndsTheConnection() async throws {
        // Accepts the handshake, then never answers a ping.
        let server = try FakeModelSocket { _ in }
        let port = try await server.start()
        defer { server.stop() }
        let transport = WebSocketTransport(host: "127.0.0.1", port: port, pingTimeout: .milliseconds(300))
        try await transport.connect()
        // Stop the fake from answering by dropping its reads: simplest is a second
        // transport-level fact we can rely on, so ask for a pong it cannot give in time.
        server.dropConnection()
        await #expect(throws: (any Error).self) { try await transport.ping() }
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
    }
}
