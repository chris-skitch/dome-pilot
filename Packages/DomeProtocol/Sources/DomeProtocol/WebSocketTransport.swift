import Foundation
import Network

/// `RobotTransport` over a plain `ws://` WebSocket, for the real unit and for `sim/fake_r2.py`.
///
/// This speaks the WebSocket protocol itself over TCP instead of using `URLSession`,
/// because of how a real unit behaves (measured on firmware version 15):
/// - it sends about 11 000 empty pings a second, all the time;
/// - it drops the connection after about 7.5 s unless it has received a pong;
/// - one pong a second is enough to keep the connection open.
/// `URLSessionWebSocketTask` answers every one of those pings and then loses replies,
/// pongs and connections. Here pings are skipped cheaply and answered at most once per
/// `pongInterval`.
///
/// All state is confined to `queue`.
public final class WebSocketTransport: RobotTransport, @unchecked Sendable {
    /// At most one pong is sent per interval, however many pings arrive.
    static let pongInterval: TimeInterval = 1
    /// Once a peer has shown the ping flood, this long with nothing at all arriving means
    /// the link is dead. The flood is thousands of frames a second, so silence is the
    /// quickest sign of a lost link: far quicker than waiting for a ping of ours to time out.
    static let silenceLimit: TimeInterval = 5
    /// Pings seen before the peer counts as one that floods.
    static let floodThreshold = 200
    static let maximumMessageSize = 8 * 1024 * 1024

    private enum Phase {
        case idle
        case connecting
        case open
        case closed(TransportError)
    }

    private let host: String
    private let port: Int
    private let connectTimeout: Duration
    private let pingTimeout: Duration
    private let queue = DispatchQueue(label: "DomeProtocol.WebSocketTransport")

    private var phase = Phase.idle
    private var connection: NWConnection?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var handshakeDone = false
    private var buffer = [UInt8]()
    private var fragments: (text: Bool, bytes: [UInt8])?
    private var inbox = [TransportMessage]()
    private var receivers = [(id: Int, continuation: CheckedContinuation<TransportMessage, Error>)]()
    private var pongWaiters = [(id: Int, continuation: CheckedContinuation<Void, Error>)]()
    private var nextID = 0
    /// Uptime, not wall-clock time: the clock can step when the device leaves the model's
    /// own network and syncs, and that must not hold back a pong.
    private var lastPong = DispatchTime(uptimeNanoseconds: 0)
    private var lastInbound = DispatchTime.now()
    private var pingsSeen = 0
    /// receive() calls cancelled before they were registered.
    private var cancelledReceives = Set<Int>()

    public init(host: String, port: Int, connectTimeout: Duration = .seconds(5),
                pingTimeout: Duration = ProtocolConstants.pingTimeout) {
        self.host = host
        self.port = port
        self.connectTimeout = connectTimeout
        self.pingTimeout = pingTimeout
    }

    deinit {
        connection?.cancel()
    }

    // MARK: RobotTransport

    public func connect() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { self.startConnecting(continuation) }
        }
    }

    public func send(_ message: TransportMessage) async throws {
        let frame: [UInt8]
        switch message {
        case .text(let text): frame = Self.frame(opcode: 0x1, payload: Array(text.utf8))
        case .data(let data): frame = Self.frame(opcode: 0x2, payload: Array(data))
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard case .open = self.phase, let connection = self.connection else {
                    continuation.resume(throwing: self.closedError ?? TransportError.notConnected)
                    return
                }
                connection.send(content: Data(frame), completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: TransportError.closed(reason: "send failed: \(error.localizedDescription)"))
                    } else {
                        continuation.resume()
                    }
                })
            }
        }
    }

    public func receive() async throws -> TransportMessage {
        let id = queue.sync { () -> Int in nextID += 1; return nextID }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TransportMessage, Error>) in
                queue.async {
                    // Task.isCancelled cannot be read here (this block is not in the task),
                    // so a cancel that came first is remembered by id.
                    if self.cancelledReceives.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                    } else if !self.inbox.isEmpty {
                        continuation.resume(returning: self.inbox.removeFirst())
                    } else if let error = self.closedError {
                        continuation.resume(throwing: error)
                    } else if case .open = self.phase {
                        self.receivers.append((id, continuation))
                    } else {
                        continuation.resume(throwing: TransportError.notConnected)
                    }
                }
            }
        } onCancel: {
            queue.async {
                guard let index = self.receivers.firstIndex(where: { $0.id == id }) else {
                    // Not registered yet (or already answered): leave a note for the
                    // registration, bounded so answered ones cannot pile up.
                    if self.cancelledReceives.count < 64 { self.cancelledReceives.insert(id) }
                    return
                }
                self.receivers.remove(at: index).continuation.resume(throwing: CancellationError())
            }
        }
    }

    public func ping() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard case .open = self.phase, let connection = self.connection else {
                    continuation.resume(throwing: self.closedError ?? TransportError.notConnected)
                    return
                }
                self.nextID += 1
                let id = self.nextID
                self.pongWaiters.append((id, continuation))
                connection.send(content: Data(Self.frame(opcode: 0x9, payload: [])), completion: .idempotent)
                self.queue.asyncAfter(deadline: .now() + Self.seconds(self.pingTimeout)) {
                    guard let index = self.pongWaiters.firstIndex(where: { $0.id == id }) else { return }
                    self.pongWaiters.remove(at: index).continuation.resume(throwing: TransportError.pingTimedOut)
                    self.finish(.pingTimedOut)
                }
            }
        }
    }

    public func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if case .open = self.phase, let connection = self.connection {
                    // Close code 1001, going away. The socket is cancelled once the frame
                    // has gone out (or after a moment, if it cannot): cancelling at once
                    // can discard it before it is sent.
                    connection.send(content: Data(Self.frame(opcode: 0x8, payload: [0x03, 0xE9])),
                                    completion: .contentProcessed { _ in connection.cancel() })
                    self.queue.asyncAfter(deadline: .now() + 1) { connection.cancel() }
                    self.finish(.closed(reason: "transport closed"), cancelConnection: false)
                } else {
                    self.finish(.closed(reason: "transport closed"))
                }
                continuation.resume()
            }
        }
    }

    // MARK: Connecting

    private var closedError: TransportError? {
        if case .closed(let error) = phase { return error }
        return nil
    }

    private func startConnecting(_ continuation: CheckedContinuation<Void, Error>) {
        switch phase {
        case .open:
            continuation.resume()
            return
        case .closed:
            continuation.resume(throwing: TransportError.closed(reason: "transport already closed"))
            return
        case .connecting:
            continuation.resume(throwing: TransportError.closed(reason: "already connecting"))
            return
        case .idle:
            break
        }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            phase = .closed(.closed(reason: "bad port"))
            continuation.resume(throwing: TransportError.closed(reason: "bad port"))
            return
        }
        phase = .connecting
        connectContinuation = continuation

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: NWParameters(tls: nil, tcp: tcp))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendHandshake()
                self.readMore()
            case .failed(let error), .waiting(let error):
                self.finish(.closed(reason: error.localizedDescription))
            case .cancelled:
                self.finish(.closed(reason: "cancelled"))
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.seconds(connectTimeout)) { [weak self] in
            guard let self, case .connecting = self.phase else { return }
            self.finish(.connectTimedOut)
        }
    }

    private func sendHandshake() {
        var key = [UInt8](repeating: 0, count: 16)
        for index in key.indices { key[index] = UInt8.random(in: 0...255) }
        let hostHeader = host.contains(":") ? "[\(host)]" : host
        let request = "GET / HTTP/1.1\r\n"
            + "Host: \(hostHeader):\(port)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(Data(key).base64EncodedString())\r\n"
            + "Sec-WebSocket-Version: 13\r\n\r\n"
        connection?.send(content: Data(request.utf8), completion: .idempotent)
    }

    // MARK: Reading

    private func readMore() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lastInbound = .now()
                self.buffer.append(contentsOf: data)
                self.process()
            }
            if let error {
                self.finish(.closed(reason: error.localizedDescription))
            } else if isComplete {
                self.finish(.closed(reason: "closed by the other end"))
            } else if self.closedError == nil {
                self.readMore()
            }
        }
    }

    private func process() {
        if !handshakeDone {
            guard let end = Self.headerEnd(in: buffer) else {
                if buffer.count > 16 * 1024 { finish(.closed(reason: "bad handshake reply")) }
                return
            }
            let head = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeFirst(end)
            guard head.hasPrefix("HTTP/1.1 101") || head.hasPrefix("HTTP/1.0 101") else {
                finish(.closed(reason: "not a WebSocket: \(head.prefix(40))"))
                return
            }
            handshakeDone = true
            if case .connecting = phase {
                phase = .open
                connectContinuation?.resume()
                connectContinuation = nil
                watchForSilence()
            }
        }

        var index = 0
        var pingPayload: [UInt8]?
        let count = buffer.count
        while count - index >= 2 {
            let first = buffer[index], second = buffer[index + 1]
            // The flood: an empty unmasked ping.
            if first == 0x89, second == 0 {
                pingPayload = []
                pingsSeen &+= 1
                index += 2
                continue
            }
            let final = first & 0x80 != 0
            let opcode = first & 0x0F
            let masked = second & 0x80 != 0
            var length = Int(second & 0x7F)
            var header = 2
            if length == 126 {
                guard count - index >= 4 else { break }
                length = Int(buffer[index + 2]) << 8 | Int(buffer[index + 3])
                header = 4
            } else if length == 127 {
                guard count - index >= 10 else { break }
                var value: UInt64 = 0
                for offset in 2..<10 { value = value << 8 | UInt64(buffer[index + offset]) }
                guard value <= UInt64(Self.maximumMessageSize) else {
                    finish(.closed(reason: "message too large"))
                    return
                }
                length = Int(value)
                header = 10
            }
            if masked { header += 4 }
            guard length <= Self.maximumMessageSize else {
                finish(.closed(reason: "message too large"))
                return
            }
            guard count - index >= header + length else { break }
            var payload = Array(buffer[(index + header)..<(index + header + length)])
            if masked {
                let mask = Array(buffer[(index + header - 4)..<(index + header)])
                for position in payload.indices { payload[position] ^= mask[position % 4] }
            }
            index += header + length

            switch opcode {
            case 0x9:
                pingPayload = payload
            case 0xA:
                let waiters = pongWaiters
                pongWaiters = []
                for waiter in waiters { waiter.continuation.resume() }
            case 0x8:
                connection?.send(content: Data(Self.frame(opcode: 0x8, payload: Array(payload.prefix(2)))), completion: .idempotent)
                let code = payload.count >= 2 ? Int(payload[0]) << 8 | Int(payload[1]) : 1005
                buffer.removeFirst(index)
                finish(.closed(reason: "closed by the other end, code \(code)"))
                return
            case 0x1, 0x2:
                if final {
                    deliver(payload, text: opcode == 0x1)
                } else {
                    fragments = (opcode == 0x1, payload)
                }
            case 0x0:
                guard var pending = fragments else { break }
                pending.bytes.append(contentsOf: payload)
                guard pending.bytes.count <= Self.maximumMessageSize else {
                    finish(.closed(reason: "message too large"))
                    return
                }
                if final {
                    fragments = nil
                    deliver(pending.bytes, text: pending.text)
                } else {
                    fragments = pending
                }
            default:
                break
            }
        }
        if index > 0 { buffer.removeFirst(index) }

        let now = DispatchTime.now()
        if let pingPayload, case .open = phase,
           Double(now.uptimeNanoseconds &- lastPong.uptimeNanoseconds) / 1e9 >= Self.pongInterval {
            lastPong = now
            connection?.send(content: Data(Self.frame(opcode: 0xA, payload: pingPayload)), completion: .idempotent)
        }
    }

    /// Checks once a second while the connection is open (see `silenceLimit`).
    private func watchForSilence() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, case .open = self.phase else { return }
            let quiet = Double(DispatchTime.now().uptimeNanoseconds &- self.lastInbound.uptimeNanoseconds) / 1e9
            if self.pingsSeen >= Self.floodThreshold, quiet >= Self.silenceLimit {
                self.finish(.closed(reason: "nothing received for \(Int(quiet)) s"))
            } else {
                self.watchForSilence()
            }
        }
    }

    private func deliver(_ bytes: [UInt8], text: Bool) {
        let message: TransportMessage = text ? .text(String(decoding: bytes, as: UTF8.self)) : .data(Data(bytes))
        if receivers.isEmpty {
            inbox.append(message)
        } else {
            receivers.removeFirst().continuation.resume(returning: message)
        }
    }

    /// Ends the connection once. Messages already received stay readable; after them
    /// `receive()` throws.
    private func finish(_ error: TransportError, cancelConnection: Bool = true) {
        if case .closed = phase { return }
        let wasConnecting: Bool
        if case .connecting = phase { wasConnecting = true } else { wasConnecting = false }
        phase = .closed(error)
        if wasConnecting {
            connectContinuation?.resume(throwing: error)
        }
        connectContinuation = nil
        let waitingReceivers = receivers
        receivers = []
        for receiver in waitingReceivers { receiver.continuation.resume(throwing: error) }
        let waitingPongs = pongWaiters
        pongWaiters = []
        for waiter in waitingPongs { waiter.continuation.resume(throwing: error) }
        connection?.stateUpdateHandler = nil
        if cancelConnection { connection?.cancel() }
    }

    // MARK: Framing

    /// A client frame: final, masked as the protocol requires of clients.
    static func frame(opcode: UInt8, payload: [UInt8]) -> [UInt8] {
        var frame: [UInt8] = [0x80 | opcode]
        let length = payload.count
        if length < 126 {
            frame.append(0x80 | UInt8(length))
        } else if length <= 0xFFFF {
            frame.append(0x80 | 126)
            frame.append(UInt8(length >> 8))
            frame.append(UInt8(length & 0xFF))
        } else {
            frame.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((UInt64(length) >> UInt64(shift)) & 0xFF)) }
        }
        let mask: [UInt8] = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        frame.reserveCapacity(frame.count + length)
        for (position, byte) in payload.enumerated() { frame.append(byte ^ mask[position % 4]) }
        return frame
    }

    /// Index just past the blank line that ends the HTTP reply, if it has all arrived.
    static func headerEnd(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        for index in 0...(bytes.count - 4)
        where bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10 {
            return index + 4
        }
        return nil
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// The factory used for real units.
public struct WebSocketTransportFactory: TransportFactory {
    public var connectTimeout: Duration

    public init(connectTimeout: Duration = .seconds(5)) {
        self.connectTimeout = connectTimeout
    }

    public func makeTransport(host: String, port: Int) -> any RobotTransport {
        WebSocketTransport(host: host, port: port, connectTimeout: connectTimeout)
    }
}
