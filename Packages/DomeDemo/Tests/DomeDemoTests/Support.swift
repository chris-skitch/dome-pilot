import Foundation
import CoreGraphics
import ImageIO
import Testing
import DomeProtocol
@testable import DomeDemo

/// Collects everything a transport delivers, in a background task, so tests can drive a
/// `ManualClock` and then look at what arrived.
actor Inbox {
    private(set) var messages: [TransportMessage] = []
    private(set) var endError: TransportError?
    private var task: Task<Void, Never>?

    func start(_ transport: any RobotTransport) {
        task = Task {
            while !Task.isCancelled {
                do {
                    let m = try await transport.receive()
                    self.append(m)
                } catch let e as TransportError {
                    self.finish(e)
                    return
                } catch {
                    return
                }
            }
        }
    }

    private func append(_ m: TransportMessage) { messages.append(m) }
    private func finish(_ e: TransportError) { endError = e }
    func stop() { task?.cancel() }

    var texts: [String] { messages.compactMap { if case .text(let t) = $0 { t } else { nil } } }
    var frames: [Data] { messages.compactMap { if case .data(let d) = $0 { d } else { nil } } }
    var parsed: [InboundMessage] { texts.flatMap { InboundMessage.parse(frame: $0) } }
    var states: [RobotState] { parsed.compactMap { if case .state(let s) = $0 { s } else { nil } } }
    var responses: [CommandResponse] { parsed.compactMap { if case .response(let r) = $0 { r } else { nil } } }
}

/// Polls with task yields (never real sleeps) until `condition` holds.
@discardableResult
func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

/// Waits until `count` tasks are suspended in the clock.
func waitForSleepers(_ clock: ManualClock, atLeast count: Int = 1) async {
    for _ in 0..<20_000 {
        if clock.sleeperCount >= count { return }
        await Task.yield()
    }
}

let testIdentity = ClientIdentity(uuid: "11111111-2222-3333-4444-555555555555", deviceName: "Test phone")

/// A control-socket client with a counter for `seq`, like `RobotSession` will be.
final class Client: @unchecked Sendable {
    let transport: any RobotTransport
    let inbox = Inbox()
    private var seq = 0

    init(transport: any RobotTransport) { self.transport = transport }

    static func control(_ unit: DemoUnit, host: String = "10.0.0.5") async throws -> Client {
        let client = Client(transport: unit.makeTransport(host: host, port: ProtocolConstants.controlPort))
        try await client.transport.connect()
        await client.inbox.start(client.transport)
        return client
    }

    static func camera(_ unit: DemoUnit, host: String = "10.0.0.5") async throws -> Client {
        let client = Client(transport: unit.makeTransport(host: host, port: ProtocolConstants.videoPort))
        try await client.transport.connect()
        await client.inbox.start(client.transport)
        return client
    }

    /// Sends a command; returns the `seq` used, nil when the command carries none.
    @discardableResult
    func send(_ command: RobotCommand) async throws -> Int? {
        var used: Int?
        if command.carriesSeq {
            seq += 1
            used = seq
        }
        try await transport.send(.text(command.wireText(seq: used)))
        return used
    }

    func sendRaw(_ text: String) async throws { try await transport.send(.text(text)) }

    func response(cmd: String, seq: Int) async -> CommandResponse? {
        await eventually { await inbox.responses.contains { $0.cmd == cmd && $0.seq == seq } }
        return await inbox.responses.first { $0.cmd == cmd && $0.seq == seq }
    }

    /// Sends a command that is answered and waits for the matching reply.
    func request(_ command: RobotCommand) async throws -> CommandResponse {
        let s = try await send(command)
        let r = await response(cmd: command.name, seq: s ?? -1)
        return try #require(r, "no reply to \(command.name)")
    }

    /// `grantAccess` plus the follow-up the maker's app sends: `user_control` true.
    @discardableResult
    func login(_ identity: ClientIdentity = testIdentity, takeControl: Bool = true) async throws -> CommandResponse {
        let r = try await request(.grantAccess(uuid: identity.uuid, deviceName: identity.deviceName))
        if r.isOK && takeControl { try await send(.userControl(enable: true)) }
        return r
    }

    func close() async {
        await transport.close()
        await inbox.stop()
    }
}

/// A unit on a manual clock, in direct mode by default so any client may log in.
struct Rig {
    let clock = ManualClock()
    let unit: DemoUnit

    init(directMode: Bool = true, silenceTimeout: Duration = .milliseconds(600), paired: [ClientIdentity] = []) {
        unit = DemoUnit(clock: clock, silenceTimeout: silenceTimeout, paired: paired, directMode: directMode)
    }

    func advance(_ d: Duration) async { await clock.advance(by: d) }

    func loggedInClient() async throws -> Client {
        let c = try await Client.control(unit)
        try await c.login()
        return c
    }
}

// MARK: Image helpers

func decodeJPEG(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetType(source) as String? == "public.jpeg" else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

/// An RGBA picture, row 0 at the top.
struct Pixels {
    let width: Int, height: Int
    let bytes: [UInt8]

    func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }
}

/// Rotates `image` 90 degrees clockwise (what a viewer does to show it upright) and returns its pixels.
func rotatedClockwise(_ image: CGImage) -> Pixels? {
    let w = image.height, h = image.width
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(h)))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    return ok ? Pixels(width: w, height: h, bytes: bytes) : nil
}

/// Decodes a JPEG and rotates it clockwise, failing the test if either step fails.
func uprightPixels(_ jpeg: Data) throws -> Pixels {
    let image = try #require(decodeJPEG(jpeg), "not a JPEG")
    return try #require(rotatedClockwise(image), "rotation failed")
}

/// Renders a test card and returns its upright pixels.
func renderedPixels(pose: DemoPose, frame: Int = 1) throws -> Pixels {
    let jpeg = try #require(DemoCamera.jpeg(pose: pose, frame: frame))
    return try uprightPixels(jpeg)
}
