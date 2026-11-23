import Foundation
import Testing
import DomeProtocol
@testable import DomeSession

/// A transport.send that never completes (and is not released by close) must never wedge the
/// session: stop() and stopAll() return within a small bounded time, a stuck frame on an old
/// link cannot block the next link, request timeouts include the wait for the wire, and the
/// connection state follows the link.
@Suite(.serialized)
struct StuckSendTests {

    /// stop() / stopAll() must return within this much session clock, whatever the network does.
    static let stopBound: Duration = .seconds(2)

    static let ownedHandshake = ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"]
    static let plainHandshake = ["grantAccess", "user_control", "head-dir"]

    static func isMove(_ text: String) -> Bool { text.contains("\"move\"") && !text.contains("\"power\":0") }
    static func isMoveStop(_ text: String) -> Bool { text.contains("\"move\"") && text.contains("\"power\":0") }

    /// Advances the clock in steps until `condition` holds; the clock time it took, nil if never.
    func advance(_ h: Harness, until condition: @Sendable () -> Bool, within limit: Duration,
                 step: Duration = .milliseconds(50)) async -> Duration? {
        let start = h.clock.now.offset
        await h.quiesce()
        while h.clock.now.offset - start < limit {
            if condition() { return h.clock.now.offset - start }
            await h.clock.advance(by: step)
            await h.quiesce()
        }
        return condition() ? h.clock.now.offset - start : nil
    }

    /// Connected, stick held, and the next non-zero move swallowed in flight.
    func connectedWithASwallowedMove() async -> Harness {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        h.factory.swallowNextSend(where: Self.isMove)
        await h.clock.advance(by: .milliseconds(300))
        let f = h.factory
        #expect(await h.poll { f.swallowedCount == 1 })
        return h
    }

    /// Runs `operation` in a task and measures how much clock time it takes to return.
    func timed(_ h: Harness, _ operation: @escaping @Sendable () async -> Void) async -> Duration? {
        let done = Box(false)
        let task = Task {
            await operation()
            done.value = true
        }
        let took = await advance(h, until: { done.value }, within: .seconds(10))
        if took == nil { task.cancel() }
        return took
    }

    // MARK: stop()

    @Test func stopReturnsWhenAMoveSendNeverCompletes() async {
        let h = await connectedWithASwallowedMove()
        let s = h.session
        let f = h.factory
        let took = await timed(h) { await s.stop() }
        #expect(took != nil && took! <= Self.stopBound, "stop() took \(String(describing: took))")
        #expect(s.connectionState == .idle)
        #expect(f.transports[0].isClosed)
        #expect(f.openTransports == 0)
        // The stuck socket could not carry the stop, so it is owed on the next connection.
        h.session.setDrive(x: 0, y: 0)
        await h.connect()
        #expect(f.frames(on: 1).map(\.cmd) == Self.ownedHandshake)
        #expect(f.swallowedCount == 1, "the reconnect did not need the stuck send to finish")
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
        #expect(s.connectionState == .idle)
    }

    @Test func stopReturnsWhenUserControlFalseNeverCompletes() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        f.swallowNextSend { $0.contains("\"user_control\"") && $0.contains("false") }
        let took = await timed(h) { await s.stop() }
        #expect(took != nil && took! <= Self.stopBound, "stop() took \(String(describing: took))")
        #expect(f.swallowedCount == 1)
        #expect(s.connectionState == .idle)
        #expect(f.transports[0].isClosed)
        // The stop frames went out before user_control false. The socket then stalled, so
        // their delivery is not certain and they are sent again on the next connection.
        #expect(f.frames(on: 0).filter(\.isDrive).suffix(2).short == ["move:0", "head-dir:0"])
        s.setDrive(x: 0, y: 0)
        await h.connect()
        #expect(f.frames(on: 1).map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
    }

    @Test func stopReturnsWhenItsOwnStopFrameNeverCompletes() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        f.swallowNextSend(where: Self.isMoveStop)
        let took = await timed(h) { await s.stop() }
        #expect(took != nil && took! <= Self.stopBound, "stop() took \(String(describing: took))")
        #expect(f.swallowedCount == 1)
        #expect(s.connectionState == .idle)
        #expect(f.transports[0].isClosed)
        // Nothing went out after the stuck stop frame, and the stop is owed.
        #expect(f.frames(on: 0).last?.short == "move:100")
        s.setDrive(x: 0, y: 0)
        await h.connect()
        #expect(f.frames(on: 1).map(\.cmd) == Self.ownedHandshake)
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
    }

    // MARK: stopAll()

    @Test func stopAllReturnsWhenAMoveSendNeverCompletes() async {
        let h = await connectedWithASwallowedMove()
        let s = h.session
        let f = h.factory
        let took = await timed(h) { await s.stopAll(reason: .emergencyStop) }
        #expect(took != nil && took! <= Self.stopBound, "stopAll took \(String(describing: took))")
        #expect(f.transports[0].isClosed)
        #expect(s.connectionState != .connected)
        // The session reconnects by itself and sends the owed stop first.
        let back = await advance(h, until: { s.connectionState == .connected && f.transportCount == 2 },
                                 within: .seconds(5))
        #expect(back != nil, "state \(s.connectionState)")
        #expect(f.frames(on: 1).map(\.cmd) == Self.ownedHandshake)
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
    }

    @Test func stopAllReturnsWhenItsOwnStopFrameNeverCompletes() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        try? await s.runAction(.patrol)
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        f.swallowNextSend(where: Self.isMoveStop)
        let took = await timed(h) { await s.stopAll(reason: .released) }
        #expect(took != nil && took! <= Self.stopBound, "stopAll took \(String(describing: took))")
        #expect(f.transports[0].isClosed)
        #expect(s.connectionState != .connected)
        let back = await advance(h, until: { s.connectionState == .connected && f.transportCount == 2 },
                                 within: .seconds(5))
        #expect(back != nil, "state \(s.connectionState)")
        #expect(f.frames(on: 1).map(\.cmd) == Self.ownedHandshake)
        #expect(!f.frames(on: 1).contains { $0.cmd == "mode" && $0.mode != 0 })
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
    }

    @Test func stopAllReturnsWhenTheHeartbeatNeverCompletes() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        f.swallowNextSend { $0.contains("\"user_control\"") }
        await h.advance(by: .seconds(3))
        #expect(await h.poll { f.swallowedCount == 1 })
        let took = await timed(h) { await s.stopAll(reason: .appBackgrounded) }
        #expect(took != nil && took! <= Self.stopBound, "stopAll took \(String(describing: took))")
        #expect(s.connectionState != .connected)
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
        #expect(s.connectionState == .idle)
    }

    // MARK: Links

    @Test func aStuckSendOnTheOldLinkDoesNotBlockTheNextLink() async {
        let h = await connectedWithASwallowedMove()
        let s = h.session
        let f = h.factory
        // Abandoned after 1 to 1.25 s, then 1 s of backoff, then the new link.
        let took = await advance(h, until: { s.connectionState == .connected && f.transportCount == 2 },
                                 within: .seconds(10))
        #expect(took != nil && took! <= .seconds(3), "reconnected after \(String(describing: took))")
        #expect(f.frames(on: 1).first?.cmd == "grantAccess")
        #expect(f.frames(on: 1).map(\.cmd) == Self.ownedHandshake)
        #expect(f.swallowedCount == 1, "the stuck send is still stuck: the new link did not wait for it")
        #expect(f.maxOpenTransports == 1)
        // The new link drives normally after a fresh press.
        s.setDrive(x: 0, y: 0)
        await h.quiesce()
        s.setDrive(x: 0, y: 1)
        await h.advance(by: .seconds(1))
        let driven = f.frames(on: 1).filter { $0.cmd == "move" && $0.power == 100 }.count
        #expect(driven >= 3, "moves of power 100 on the new link: \(driven)")
        f.releaseSwallowedSends()
        await h.settle()
        #expect(s.connectionState == .connected, "a late failure of the orphaned send must not end the new link")
        await s.stop()
    }

    @Test func requestTimeoutCoversTheWaitForTheWire() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"play_sound\"") }
        let sound = Task { try await s.send(.playSound(id: 3, interrupt: true)) }
        #expect(await h.poll { f.isHoldingSend })
        let result = Box<Result<Int, SessionError>?>(nil)
        let request = Task {
            do {
                let r = try await s.request(.mute(enable: true), timeout: .milliseconds(500))
                result.value = .success(r.resultCode)
            } catch let e as SessionError {
                result.value = .failure(e)
            } catch {
                result.value = .failure(.notConnected)
            }
        }
        // Queued behind the held frame, the request's own 500 ms must still apply.
        let took = await advance(h, until: { result.value != nil }, within: .seconds(5))
        #expect(took != nil && took! >= .milliseconds(500) && took! <= .milliseconds(550),
                "request ended after \(String(describing: took))")
        #expect(result.value == .failure(.timedOut), "\(String(describing: result.value))")
        f.releaseHeldSend()
        try? await sound.value
        await request.value
        await h.quiesce()
        #expect(!f.frames.contains { $0.cmd == "mute" }, "a request that timed out in the queue was sent anyway")
        #expect(s.connectionState == .connected)
        await s.stop()
    }

    // MARK: State

    @Test func stateFollowsTheLinkAfterAStallTeardown() async {
        let h = await connectedWithASwallowedMove()
        let s = h.session
        let f = h.factory
        var seenClosed = false
        for _ in 0..<60 {
            await h.clock.advance(by: .milliseconds(50))
            await h.quiesce()
            if f.transports[0].isClosed {
                seenClosed = true
                #expect(s.connectionState == .reconnecting(attempt: 1), "\(s.connectionState)")
                break
            }
        }
        #expect(seenClosed)
        f.releaseSwallowedSends()
        await h.settle()
        await s.stop()
        #expect(s.connectionState == .idle)
    }

    @Test func startQueuedBehindAStopReportsConnecting() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"user_control\"") && $0.contains("false") }
        let stopper = Task { await s.stop() }
        #expect(await h.poll { f.isHoldingSend })
        await s.start()
        #expect(s.connectionState == .connecting)
        f.releaseHeldSend()
        await stopper.value
        #expect(s.connectionState != .idle, "a start() is pending, so the stop must not report idle")
        await h.waitUntil("reconnected") { s.connectionState == .connected && f.transportCount == 2 }
        await s.stop()
        #expect(s.connectionState == .idle)
    }

    @Test func stopDuringAStallReportsIdleAndNotConnected() async {
        let h = await connectedWithASwallowedMove()
        let s = h.session
        let f = h.factory
        let states = Box<[ConnectionState]>([])
        let stream = s.connectionStates()
        let collector = Task { for await st in stream { states.mutate { $0.append(st) } } }
        await h.settle()
        let took = await timed(h) { await s.stop() }
        #expect(took != nil)
        await h.settle()
        #expect(s.connectionState == .idle)
        #expect(states.value.last == .idle, "\(states.value)")
        #expect(!states.value.contains { if case .reconnecting = $0 { true } else { false } },
                "a stop must not report reconnecting: \(states.value)")
        collector.cancel()
        f.releaseSwallowedSends()
        await h.settle()
    }
}
