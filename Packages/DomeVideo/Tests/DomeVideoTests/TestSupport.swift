import Foundation
import CoreGraphics
import ImageIO
import DomeProtocol
@testable import DomeVideo

// MARK: - Test images

enum Corner { case topLeft, topRight, bottomLeft, bottomRight }

/// RGB of the solid quadrant colours used by `makeJPEG`.
let quadrantColors: [Corner: (r: UInt8, g: UInt8, b: UInt8)] = [
    .topLeft: (255, 0, 0),       // red
    .topRight: (0, 255, 0),      // green
    .bottomLeft: (0, 0, 255),    // blue
    .bottomRight: (255, 255, 0), // yellow
]

func makeImage(width: Int, height: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func fill(_ c: Corner, _ rect: CGRect) {
        let rgb = quadrantColors[c]!
        ctx.setFillColor(red: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
        ctx.fill(rect)
    }
    let hw = CGFloat(width) / 2, hh = CGFloat(height) / 2
    // The context is y-up: the top of the picture is the high y.
    fill(.topLeft, CGRect(x: 0, y: hh, width: hw, height: hh))
    fill(.topRight, CGRect(x: hw, y: hh, width: hw, height: hh))
    fill(.bottomLeft, CGRect(x: 0, y: 0, width: hw, height: hh))
    fill(.bottomRight, CGRect(x: hw, y: 0, width: hw, height: hh))
    return ctx.makeImage()!
}

func makeJPEG(width: Int = 64, height: Int = 32) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, makeImage(width: width, height: height),
                               [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

/// Reads the colour of one pixel, with (0,0) at the top left of the picture.
func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    bytes.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let o = (y * w + x) * 4
    return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
}

/// Which quadrant colour a pixel is closest to.
func nearestCorner(_ p: (r: Int, g: Int, b: Int)) -> Corner {
    quadrantColors.min { a, b in distance(p, a.value) < distance(p, b.value) }!.key
}

private func distance(_ p: (r: Int, g: Int, b: Int), _ q: (r: UInt8, g: UInt8, b: UInt8)) -> Int {
    abs(p.r - Int(q.r)) + abs(p.g - Int(q.g)) + abs(p.b - Int(q.b))
}

// MARK: - Fake transport

final class FakeTransport: RobotTransport, @unchecked Sendable {
    let host: String
    let port: Int
    private let lock = NSLock()
    private var queue: [TransportMessage] = []
    private var waiter: CheckedContinuation<TransportMessage, Error>?
    private var ended = false
    private var _closed = false
    private var _sent: [TransportMessage] = []
    private var _pings = 0
    private let failConnect: Bool

    init(host: String, port: Int, failConnect: Bool) {
        self.host = host; self.port = port; self.failConnect = failConnect
    }

    var wasClosed: Bool { lock.withLock { _closed } }
    var sentCount: Int { lock.withLock { _sent.count } }
    var pingCount: Int { lock.withLock { _pings } }

    func connect() async throws {
        if failConnect { throw TransportError.connectTimedOut }
    }

    func send(_ message: TransportMessage) async throws { lock.withLock { _sent.append(message) } }
    func ping() async throws { lock.withLock { _pings += 1 } }

    func receive() async throws -> TransportMessage {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if !queue.isEmpty {
                let m = queue.removeFirst(); lock.unlock(); cont.resume(returning: m)
            } else if ended {
                lock.unlock(); cont.resume(throwing: TransportError.closed(reason: "ended"))
            } else {
                waiter = cont; lock.unlock()
            }
        }
    }

    func close() async {
        let w = lock.withLock { () -> CheckedContinuation<TransportMessage, Error>? in
            _closed = true; ended = true
            defer { waiter = nil }
            return waiter
        }
        w?.resume(throwing: TransportError.closed(reason: "closed locally"))
    }

    // Script controls

    func push(_ message: TransportMessage) {
        lock.lock()
        if let w = waiter {
            waiter = nil; lock.unlock(); w.resume(returning: message)
        } else {
            queue.append(message); lock.unlock()
        }
    }

    /// The unit goes away: the pending and every later receive throws.
    func drop() {
        lock.lock()
        ended = true
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(throwing: TransportError.closed(reason: "dropped"))
    }
}

final class FakeFactory: TransportFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var _transports: [FakeTransport] = []
    private var _failNext = 0

    var transports: [FakeTransport] { lock.withLock { _transports } }
    var last: FakeTransport { transports.last! }
    func failNextConnects(_ n: Int) { lock.withLock { _failNext = n } }

    func makeTransport(host: String, port: Int) -> any RobotTransport {
        lock.withLock {
            let fail = _failNext > 0
            if fail { _failNext -= 1 }
            let t = FakeTransport(host: host, port: port, failConnect: fail)
            _transports.append(t)
            return t
        }
    }
}

// MARK: - Collectors

final class Collector<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Value] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Value>) {
        task = Task { [self] in
            for await v in stream { lock.withLock { _values.append(v) } }
        }
    }
    var values: [Value] { lock.withLock { _values } }
    func cancel() { task?.cancel() }
}

struct Harness {
    let clock = ManualClock()
    let factory = FakeFactory()
    let feed: VideoFeed
    let states: Collector<VideoState>
    let frames: Collector<VideoFrame>

    init() {
        feed = VideoFeed(endpoint: UnitEndpoint(host: "10.0.0.7"), transportFactory: factory, clock: clock)
        states = Collector(feed.states())
        frames = Collector(feed.frames())
    }

    /// Observed states without the leading `.idle` (the collector may or may not have seen it).
    var transitions: [VideoState] { Array(states.values.drop { $0 == .idle }) }
    var state: VideoState { feed.currentState }
    func settle() async { await ManualClock.settle(); await ManualClock.settle() }
    func advance(_ seconds: Double) async { await clock.advance(by: .milliseconds(Int(seconds * 1000))) }
    func startAndSettle() async { await feed.start(); await settle() }
    func frame(_ t: FakeTransport? = nil) async {
        (t ?? factory.last).push(.data(sampleJPEG)); await settle()
    }
}

let sampleJPEG = makeJPEG()
