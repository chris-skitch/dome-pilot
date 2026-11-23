import Foundation
import Testing
import DomeProtocol
import DomeSession
import DomeDemo

/// Adversarial runs against the DemoUnit with one outgoing frame held, failed or swallowed.
@Suite(.serialized)
struct GatedIntegrationTests {

    /// Review finding 1, against the unit: stop() with user_control:false held in flight,
    /// the person releases and presses again. The unit must end stopped.
    @Test func stopWithUserControlFalseHeldAndRepress() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let f = rig.factory
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        f.gateNext(.hold) { $0.contains("\"user_control\"") && $0.contains("false") }
        let stopper = Task { await s.stop() }
        await rig.waitUntil("held") { f.heldCount == 1 }
        s.setDrive(x: 0, y: 0)
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        f.releaseHeld()
        await stopper.value
        await rig.settle()
        #expect(await !rig.unit.isDriving())
        let moves = await rig.unit.frames().filter { $0.cmd == "move" }.compactMap(\.power)
        #expect(moves.last == 0, "\(moves.suffix(4))")
        await rig.advance(.seconds(5)) {
            if await rig.unit.isMoving() { Issue.record("moving at \(rig.now)") }
        }
    }

    /// Emergency stop while a non-zero move is held in flight: the move may land, but the
    /// stop frames must follow it, so the unit ends stopped.
    @Test func emergencyStopWithMoveInFlight() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let f = rig.factory
        try await s.runAction(.dance)
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        f.gateNext(.hold) { $0.contains("\"move\"") && !$0.contains("\"power\":0") }
        await rig.advance(.milliseconds(300))
        await rig.waitUntil("held") { f.heldCount == 1 }
        let estop = Task { await s.stopAll(reason: .emergencyStop) }
        await rig.settle()
        f.releaseHeld()
        await estop.value
        await rig.settle()
        let tail = await rig.unit.frames().suffix(4).map(\.short)
        #expect(tail.suffix(3) == ["move:0", "head-dir:0", "mode:0"], "\(tail)")
        #expect(await !rig.unit.isMoving())
        await rig.advance(.seconds(30), step: .milliseconds(100)) {
            s.setDrive(x: 0, y: 1)
            if await rig.unit.isMoving() { Issue.record("moving at \(rig.now)") }
        }
        await s.stop()
    }

    /// One failed heartbeat send: the session reconnects at once (it does not drive on with a
    /// dead heartbeat), and the unit keeps manual control over the following minute.
    @Test func failedHeartbeatReconnectsAndControlStaysAlive() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let f = rig.factory
        f.gateNext(.fail) { $0.contains("\"user_control\"") && $0.contains("true") }
        s.setDrive(x: 0, y: 1)
        await rig.advance(.seconds(4))
        let took = await rig.advance(until: {
            let attempts = await rig.unit.controlConnectionAttempts()
            return s.connectionState == .connected && attempts == 2
        }, within: .seconds(5))
        let attempts = await rig.unit.controlConnectionAttempts()
        #expect(took != nil, "state \(s.connectionState), attempts \(attempts)")
        // Stick still held from before the reconnect: must not drive (safety rule 3).
        await rig.advance(.seconds(2))
        #expect(await !rig.unit.isDriving())
        s.setDrive(x: 0, y: 0)
        await rig.advance(.milliseconds(100))
        s.setDrive(x: 0, y: 1)
        var lapses = 0
        await rig.advance(.seconds(60), step: .milliseconds(100)) {
            let d = await rig.unit.isDriving()
            let c = await rig.unit.isControlEnabled()
            if !(d && c) { lapses += 1 }
        }
        #expect(lapses == 0)
        s.setDrive(x: 0, y: 0)
        await rig.settle()
        await s.stop()
    }

    /// A move send that never completes and is not released by close (RobotTransport's
    /// contract promises only that close() fails a pending receive()).
    /// Regression test for "stop() and reconnect wait forever if one transport.send never
    /// completes": the session abandons the stuck send, so stop() returns.
    @Test func stopReturnsEvenIfASendNeverCompletes() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let f = rig.factory
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        f.gateNext(.swallow) { $0.contains("\"move\"") && !$0.contains("\"power\":0") }
        await rig.advance(.milliseconds(300))
        await rig.waitUntil("swallowed") { f.swallowedCount == 1 }
        let done = DoneFlag()
        _ = Task { await s.stop(); done.set() }
        let took = await rig.advance(until: { done.value }, within: .seconds(30), step: .milliseconds(100))
        #expect(took != nil, "stop() had not returned after 30 s of clock time (state \(s.connectionState))")
        #expect(await !rig.unit.isDriving())
        f.releaseSwallowed()
        await rig.settle()
    }

    /// Same stuck send, no stop(): the stall monitor ends the link; the session must be able
    /// to reconnect. Regression test: the wire is per link, so the new link's grantAccess
    /// does not wait behind the stuck frame of the old one.
    @Test func reconnectsAfterASendThatNeverCompletes() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let f = rig.factory
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        f.gateNext(.swallow) { $0.contains("\"move\"") && !$0.contains("\"power\":0") }
        await rig.advance(.milliseconds(300))
        await rig.waitUntil("swallowed") { f.swallowedCount == 1 }
        await rig.advance(.seconds(30), step: .milliseconds(100))
        let sockets = await rig.unit.connectionCounts().control
        let attempts = await rig.unit.controlConnectionAttempts()
        #expect(s.connectionState == .connected,
                "30 s after a stuck send: \(s.connectionState), attempts \(attempts), unit sockets \(sockets)")
        #expect(await !rig.unit.isDriving())
        f.releaseSwallowed()
        await rig.settle()
    }
}

final class DoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    func set() { lock.withLock { v = true } }
    var value: Bool { lock.withLock { v } }
}
