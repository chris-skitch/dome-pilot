import Foundation
import Testing
import DomeProtocol
@testable import DomeSession

/// Five proof tests from a safety review of the stop path, using the package's Harness
/// (FakeFactory's gated send). Each failed against the code the review was written for
/// and must now pass.
@Suite(.serialized)
struct ReviewProofTests {

    /// Finding 1: stop() must not let a move reach the wire after its stop frames.
    @Test func moveAfterStopFramesDuringStop() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.settle()
        let f = h.factory
        f.holdNextSend { $0.contains("\"user_control\"") && $0.contains("false") }
        let s = h.session
        let stopper = Task { await s.stop() }
        #expect(await h.poll { f.isHoldingSend })
        s.setDrive(x: 0, y: 0)   // person releases ...
        s.setDrive(x: 0, y: 1)   // ... and presses again
        await h.settle()
        f.releaseHeldSend()
        await stopper.value
        let drive = f.frames(on: 0).filter { $0.cmd == "move" }.map { $0.power ?? -1 }
        #expect(drive.last == 0, "last move on the wire before close was not a stop: \(drive)")
        #expect(f.frames(on: 0).last?.short == "user_control:0")
        #expect(f.transports[0].isClosed)
    }

    /// Finding 2: stop() racing start() — stops on the live socket, no leaked socket.
    @Test func stopRacingStart() async {
        let h = Harness()
        await h.connect()
        let f = h.factory
        f.holdNextSend { $0.contains("\"move\"") }
        h.session.setDrive(x: 0, y: 1)
        #expect(await h.poll { f.isHoldingSend })
        let s = h.session
        let stopper = Task { await s.stop() }
        await h.settle()
        await s.start()
        _ = await h.poll { f.transportCount >= 2 }
        await h.settle()
        f.releaseHeldSend()
        await stopper.value
        await h.settle()
        let t0 = f.frames(on: 0).short
        let pingsBefore = f.transports[0].pingsStarted
        for _ in 0..<100 { await h.clock.advance(by: .milliseconds(100)) }
        await h.settle()
        #expect(t0.last == "move:0" || t0.last == "user_control:0", "no stop on old socket: \(t0)")
        #expect(f.transports[0].isClosed, "old control socket leaked")
        #expect(f.transports[0].pingsStarted == pingsBefore, "pings continued on the old socket")
        #expect(f.maxOpenTransports == 1, "two control sockets were open at once")
        await s.stop()
    }

    /// Finding 3: a sequence requested before an emergency stop must not start after it.
    @Test func sequenceSurvivesEmergencyStop() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runSequence([SequenceStep(kind: .sound, value: 2)], loop: true)
        await h.settle()
        // Hold cancelSequence's mode 0 so runSequence(B) is suspended inside it.
        let f = h.factory
        f.holdNextSend { $0.contains("\"mode\":0") }
        let s = h.session
        let runner = Task { try await s.runSequence([SequenceStep(kind: .mode, value: ActionMode.patrol.rawValue)], loop: true) }
        #expect(await h.poll { f.isHoldingSend })
        let estop = Task { await s.stopAll(reason: .emergencyStop) }
        await h.settle()
        f.releaseHeldSend()
        try await runner.value
        await estop.value
        await h.settle()
        for _ in 0..<40 { await h.clock.advance(by: .seconds(1)) }
        await h.settle()
        let tail = f.frames.filter { $0.cmd == "mode" || $0.isDrive }.short
        let lastStop = tail.lastIndex(of: "mode:0") ?? -1
        let travelAfter = tail.indices.contains { $0 > lastStop && tail[$0] == "mode:\(ActionMode.patrol.rawValue)" }
        #expect(!travelAfter, "travelling mode sent after the emergency stop: \(tail)")
        #expect(!tail.contains("mode:\(ActionMode.patrol.rawValue)"))
        await s.stop()
    }

    /// Finding 4: a travelling action running when the link drops is stopped after reconnect.
    @Test func actionSurvivesReconnect() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runAction(.patrol)
        await h.settle()
        h.factory.current.closeFromUnit()
        let s = h.session
        _ = await h.poll { s.connectionState == .reconnecting(attempt: 1) }
        await h.settle()
        await s.stopAll(reason: .connectionLost)   // what the app would do on .reconnecting
        for _ in 0..<20 { await h.clock.advance(by: .milliseconds(100)) }
        _ = await h.poll { s.connectionState == .connected }
        await h.settle()
        for _ in 0..<50 { await h.clock.advance(by: .milliseconds(100)) }
        await h.settle()
        let t1 = h.factory.frames(on: 1).short
        #expect(t1.contains("mode:0"), "patrol (30 s) still running after reconnect, no mode 0 sent")
        await s.stop()
    }

    /// Finding 6: one failed user_control send must not end the heartbeat silently.
    @Test func heartbeatDiesSilently() async {
        let h = Harness()
        await h.connect()
        h.factory.failNextSend { $0.contains("\"user_control\"") && $0.contains("true") }
        h.session.setDrive(x: 0, y: 1)
        for _ in 0..<200 { await h.clock.advance(by: .milliseconds(100)) }
        await h.settle()
        let uc = h.factory.frames.filter { $0.cmd == "user_control" }.count
        #expect(uc > 2, "heartbeat stopped while still connected and driving")
        #expect(h.factory.transportCount == 2, "the failed send did not lead to a reconnect")
        #expect(h.session.connectionState == .connected)
        await h.session.stop()
    }
}

@Suite(.serialized)
struct SafetyReviewTests {

    // MARK: Finding 1 — stop() and the drive loops

    @Test func stopAllDuringStopDoesNotRestartTheLoops() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        let f = h.factory
        f.holdNextSend { $0.contains("\"user_control\"") && $0.contains("false") }
        let s = h.session
        let stopper = Task { await s.stop() }
        #expect(await h.poll { f.isHoldingSend })
        // The app's own stopAll (restarting the loops) runs while stop() is waiting.
        // (Its stop frames queue behind the held frame, so it cannot finish before the release.)
        let appStop = Task { await s.stopAll(reason: .released) }
        await h.settle()
        s.setDrive(x: 0, y: 0)
        s.setDome(direction: 0)
        s.setDrive(x: 0, y: 1)
        s.setDome(direction: 1)
        await h.settle()
        f.releaseHeldSend()
        await stopper.value
        await appStop.value
        await h.settle()
        let t0 = f.frames(on: 0)
        let afterUC = t0.drop { !($0.cmd == "user_control" && $0.enable == false) }
        // Only stop frames (from the app's own stopAll) may follow user_control false.
        #expect(afterUC.first?.short == "user_control:0", "\(t0.short)")
        #expect(afterUC.dropFirst().allSatisfy { $0.short == "move:0" || $0.short == "head-dir:0" }, "\(t0.short)")
        let lastDrive = t0.filter(\.isDrive).last
        #expect(lastDrive?.short == "head-dir:0" || lastDrive?.short == "move:0")
        #expect(f.transports[0].isClosed)
        #expect(h.session.connectionState == .idle)
    }

    // MARK: Finding 2 — lifecycle, one socket

    @Test func stopRacingStartLeavesOneSocketEndingInStops() async {
        let h = Harness()
        await h.connect()
        let f = h.factory
        f.holdNextSend { $0.contains("\"move\"") }
        h.session.setDrive(x: 0, y: 1)
        #expect(await h.poll { f.isHoldingSend })
        let s = h.session
        let stopper = Task { await s.stop() }
        await h.settle()
        await s.start()
        await h.settle()
        #expect(f.transportCount == 1, "a second socket was opened while the first was still live")
        f.releaseHeldSend()
        await stopper.value
        await h.waitUntil("reconnected") { s.connectionState == .connected && f.transportCount == 2 }
        await h.quiesce()
        #expect(f.frames(on: 0).suffix(4).short == ["move:100", "move:0", "head-dir:0", "user_control:0"])
        #expect(f.transports[0].isClosed)
        #expect(!f.transports[1].isClosed)
        #expect(f.maxOpenTransports == 1)
        // The stop was delivered, so nothing is owed on the new socket.
        #expect(f.frames(on: 1).map(\.cmd) == ["grantAccess", "user_control", "head-dir"])
        await s.stop()
        #expect(f.openTransports == 0)
    }

    @Test func endpointChangeClosesTheOldSocketBeforeOpeningTheNew() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        await h.session.updateEndpoint(UnitEndpoint(host: "10.0.0.77"))
        let s = h.session
        let f = h.factory
        await h.waitUntil("connected to new address") { s.connectionState == .connected && f.transportCount == 2 }
        await h.quiesce()
        #expect(f.frames(on: 0).filter(\.isDrive).suffix(2).short == ["move:0", "head-dir:0"])
        #expect(f.transports[0].isClosed)
        #expect(f.maxOpenTransports == 1)
        #expect(f.frames(on: 1).map(\.cmd) == ["grantAccess", "user_control", "head-dir"])
        await s.stop()
    }

    // MARK: Finding 3 — stop epoch

    @Test func actionQueuedBehindAFrameIsDroppedByAStop() async throws {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"play_sound\"") }
        let sound = Task { try await s.send(.playSound(id: 4, interrupt: true)) }
        #expect(await h.poll { f.isHoldingSend })
        let action = Task { try await s.runAction(.patrol) }   // queued behind the sound
        await h.settle()
        let stop = Task { await s.stopAll(reason: .released) }
        await h.settle()
        f.releaseHeldSend()
        try await sound.value
        try await action.value
        await stop.value
        let modes = f.frames.filter { $0.cmd == "mode" }.short
        #expect(!modes.contains("mode:\(ActionMode.patrol.rawValue)"), "\(modes)")
        #expect(f.frames.suffix(3).short == ["play_sound:4", "move:0", "head-dir:0"])
        #expect(s.logEntries().contains { $0.text.contains("not sent: a stop happened first") })
        await s.stop()
    }

    @Test func projectorActionWaitingOnVoiceOffIsDroppedByAStop() async throws {
        let h = Harness { $0.grantRobot = ["timestamp": .int(1000), "projector": .int(0), "voice_recognition": .bool(true)] }
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"voice_recognition\"") }
        let action = Task { try await s.runAction(.projector1) }
        #expect(await h.poll { f.isHoldingSend })
        let estop = Task { await s.stopAll(reason: .emergencyStop) }
        await h.settle()
        f.releaseHeldSend()
        try await action.value
        await estop.value
        let modes = f.frames.filter { $0.cmd == "mode" }.map(\.mode)
        #expect(modes == [0], "\(modes)")
        await s.stop()
    }

    // MARK: Finding 4 — stop owed

    @Test func stopOwedIsSentFirstAfterReconnect() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runAction(.patrol)
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.session.stopAll(reason: .connectionLost)
        await h.advance(by: .seconds(1))
        let s = h.session
        await h.waitUntil("connected") { s.connectionState == .connected }
        await h.quiesce()
        #expect(h.factory.frames(on: 1).short
                == ["grantAccess:-9", "move:0", "head-dir:0", "mode:0", "user_control:1", "move:0", "head-dir:0"])
        // Once delivered, nothing is owed: a plain stop sends no mode 0.
        let n = h.factory.frameCount
        await s.stopAll(reason: .released)
        #expect(h.factory.frames(after: n).short == ["move:0", "head-dir:0"])
        await s.stop()
    }

    @Test func stopIsOwedAfterALostLinkEvenWhenNothingWasRunning() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.advance(by: .seconds(1))
        let s = h.session
        await h.waitUntil("connected") { s.connectionState == .connected }
        await h.quiesce()
        // After a lost link the stop frames are always owed: "sent" on a dying socket proves nothing.
        #expect(h.factory.frames(on: 1).map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        await s.stop()
    }

    @Test func stopOwedSurvivesStopAndStart() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runAction(.dance)
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.session.stop()
        await h.connect()
        #expect(h.factory.frames(on: 1).map(\.cmd).prefix(4) == ["grantAccess", "move", "head-dir", "mode"])
        await h.session.stop()
    }

    // MARK: Finding 5 — mode 0 does not depend on the duration table

    @Test func modeZeroSentForTravellingActionsWhateverTheTable() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runAction(.patrol)   // table says 30 s; may be open-ended
        await h.advance(by: .seconds(40), step: .milliseconds(500))
        var n = h.factory.frameCount
        await h.session.stopAll(reason: .released)
        #expect(h.factory.frames(after: n).short == ["move:0", "head-dir:0", "mode:0"])
        n = h.factory.frameCount
        await h.session.stopAll(reason: .released)
        #expect(h.factory.frames(after: n).short == ["move:0", "head-dir:0"])

        // A finished sequence (sounds only) still gets a mode 0 on the next stop.
        try await h.session.runSequence([SequenceStep(kind: .sound, value: 2)], loop: false)
        await h.advance(by: .seconds(5), step: .milliseconds(500))
        n = h.factory.frameCount
        await h.session.stopAll(reason: .appBackgrounded)
        #expect(h.factory.frames(after: n).short == ["move:0", "head-dir:0", "mode:0"])

        // A travelling mode sent with send() counts too.
        try await h.session.send(.mode(ActionMode.walkCircle.rawValue))
        await h.advance(by: .seconds(30), step: .milliseconds(500))
        n = h.factory.frameCount
        await h.session.stopAll(reason: .videoStalled)
        #expect(h.factory.frames(after: n).short == ["move:0", "head-dir:0", "mode:0"])
        await h.session.stop()
    }

    // MARK: Finding 6 — a failed send in any loop is connection loss

    private func singleSendFailureReconnects(press: (RobotSession) -> Void,
                                             match: @escaping @Sendable (String) -> Bool) async {
        let h = Harness()
        await h.connect()
        h.factory.failNextSend(where: match)
        press(h.session)
        await h.waitReconnecting()
        #expect(h.factory.transports[0].isClosed)
        await h.advance(by: .seconds(1))
        let s = h.session
        await h.waitUntil("reconnected") { s.connectionState == .connected && h.factory.transportCount == 2 }
        await h.quiesce()
        #expect(h.factory.maxOpenTransports == 1)
        // The best-effort stop went out before the close; it is still owed on the next link.
        #expect(h.factory.frames(on: 0).filter(\.isDrive).suffix(2).short == ["move:0", "head-dir:0"])
        // After a lost link the stop frames are always owed: "sent" on a dying socket proves nothing.
        #expect(h.factory.frames(on: 1).map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        await s.stop()
    }

    @Test func driveLoopSendFailureReconnects() async {
        await singleSendFailureReconnects(press: { $0.setDrive(x: 0, y: 1) },
                                          match: { $0.contains("\"move\"") && $0.contains("\"power\":100") })
    }

    @Test func domeLoopSendFailureReconnects() async {
        await singleSendFailureReconnects(press: { $0.setDome(direction: 1) },
                                          match: { $0.contains("\"head-dir\"") && $0.contains("\"dir\":1") })
    }

    @Test func heartbeatSendFailureReconnects() async {
        let h = Harness()
        await h.connect()
        h.factory.failNextSend { $0.contains("\"user_control\"") }
        await h.advance(by: .seconds(3))
        await h.waitReconnecting()
        #expect(h.factory.transports[0].isClosed)
        await h.advance(by: .seconds(1))
        let s = h.session
        await h.waitUntil("reconnected") { s.connectionState == .connected && h.factory.transportCount == 2 }
        await h.advance(by: .seconds(3))
        #expect(h.factory.frames(on: 1).filter { $0.cmd == "user_control" }.count == 2)
        await s.stop()
    }

    // MARK: Finding 7 — ping-failure stop frames, slow sends

    @Test func pingTimeoutSendsBestEffortStopsBeforeClosing() async {
        let h = Harness { $0.pingMode = .hang }
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        h.session.setDome(direction: 1)
        await h.quiesce()
        await h.advance(by: .seconds(24), step: .milliseconds(100))
        await h.waitReconnecting()
        let t0 = h.factory.frames(on: 0)
        #expect(t0.suffix(2).short == ["move:0", "head-dir:0"], "\(t0.suffix(4).short)")
        #expect(h.factory.transports[0].isClosed)
        await h.advance(by: .seconds(1))
        let s = h.session
        await h.waitUntil("reconnected") { s.connectionState == .connected && h.factory.transportCount == 2 }
        // After a lost link the stop frames are always owed: "sent" on a dying socket proves nothing.
        #expect(h.factory.frames(on: 1).map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        await s.stop()
    }

    @Test func sendStuckForMoreThanOneSecondIsConnectionLoss() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        let t0 = h.clock.now.offset
        f.holdNextSend { $0.contains("\"move\"") }
        await h.clock.advance(by: .milliseconds(300))   // the next move is now stuck in flight
        #expect(await h.poll { f.isHoldingSend })
        var lostAt: Duration?
        for _ in 0..<40 {
            await h.clock.advance(by: .milliseconds(50))
            await h.quiesce()
            if case .reconnecting = s.connectionState { lostAt = h.clock.now.offset - t0; break }
        }
        let lost = lostAt ?? .seconds(99)
        #expect(lost > .milliseconds(1300) && lost <= .milliseconds(2000), "connection loss noticed at \(lost)")
        #expect(f.transports[0].isClosed)
        await h.advance(by: .seconds(1))
        await h.waitUntil("reconnected") { s.connectionState == .connected && f.transportCount == 2 }
        await h.quiesce()
        // The socket was stuck, so the stop could not be delivered: it is owed and sent first.
        #expect(f.frames(on: 1).map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        await s.stop()
    }

    // MARK: Finding 8 — single FIFO sender

    @Test func wireOrderIsCallOrderWhateverThePriority() async throws {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"play_sound\"") }
        let a = Task(priority: .background) { try await s.send(.playSound(id: 1, interrupt: true)) }
        #expect(await h.poll { f.isHoldingSend })
        let n = f.frameCount
        let b = Task(priority: .high) { try await s.send(.mode(ActionMode.frontLED.rawValue)) }
        await h.settle()
        let c = Task(priority: .low) { try await s.send(.playSound(id: 2, interrupt: true)) }
        await h.settle()
        let d = Task(priority: .userInitiated) { try await s.send(.userControl(enable: true)) }
        await h.settle()
        #expect(f.frameCount == n, "a frame overtook the one in flight")
        f.releaseHeldSend()
        try await a.value
        try await b.value
        try await c.value
        try await d.value
        #expect(f.frames(after: n).short
                == ["play_sound:1", "mode:\(ActionMode.frontLED.rawValue)", "play_sound:2", "user_control:1"])
        await s.stop()
    }

    @Test func stopFramesCannotOvertakeAnActionInFlight() async throws {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        f.holdNextSend { $0.contains("\"mode\":\(ActionMode.patrol.rawValue)") }
        let action = Task(priority: .low) { try await s.runAction(.patrol) }
        #expect(await h.poll { f.isHoldingSend })
        let stop = Task(priority: .high) { await s.stopAll(reason: .released) }
        await h.settle()
        f.releaseHeldSend()
        try await action.value
        await stop.value
        #expect(f.frames.suffix(4).short == ["mode:\(ActionMode.patrol.rawValue)", "move:0", "head-dir:0", "mode:0"])
        await s.stop()
    }

    // MARK: Finding 9 — close before signal, late deadlines, transition rate

    @Test func lateDriveTickIsReanchoredNotBurst() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let f = h.factory
        let t0 = h.clock.now.offset
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        f.holdNextSend { $0.contains("\"move\"") }
        await h.clock.advance(by: .milliseconds(300))
        #expect(await h.poll { f.isHoldingSend })
        for _ in 0..<9 { await h.clock.advance(by: .milliseconds(100)) }   // held 900 ms (< 1 s stall limit)
        f.releaseHeldSend()
        await h.quiesce()
        await h.advance(by: .seconds(1))
        let times = h.moves.map { $0.time - t0 }
        #expect(times == [.zero, .milliseconds(1200), .milliseconds(1500), .milliseconds(1800), .milliseconds(2100)],
                "\(times)")
        #expect(s.connectionState == .connected)
        await s.stop()
    }

    @Test func pressReleaseJitterIsRateLimitedButReleaseAlwaysSent() async {
        let h = Harness()
        await h.connect()
        let s = h.session
        let t0 = h.clock.now.offset
        for _ in 0..<20 {
            s.setDrive(x: 0, y: 1)
            await h.quiesce()
            s.setDrive(x: 0, y: 0)
            await h.quiesce()
        }
        // Without the limit this was 40 frames at the same instant.
        #expect(h.moves.map(\.power) == [100, 0], "\(h.moves.map(\.power))")
        // A press inside the spacing waits for it ...
        s.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.moves.count == 2)
        await h.advance(by: .milliseconds(50), step: .milliseconds(10))
        #expect(h.moves.last?.power == 100 && h.moves.last?.time == t0 + .milliseconds(50))
        // ... but a release is never delayed.
        s.setDrive(x: 0, y: 0)
        await h.quiesce()
        #expect(h.moves.last?.power == 0 && h.moves.last?.time == t0 + .milliseconds(50))
        await s.stop()
    }

    // MARK: Stop reasons

    @Test func stopReasonsAreReported() async {
        let h = Harness()
        let s = h.session
        #expect(s.lastStopReason == nil)
        let seen = Box<[StopReason]>([])
        let stream = s.lastStopReasons()
        let collector = Task { for await r in stream { seen.mutate { $0.append(r) } } }
        await h.connect()
        await s.stopAll(reason: .videoStalled)
        #expect(s.lastStopReason == .videoStalled)
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        #expect(s.lastStopReason == .connectionLost)
        await s.stop()
        await h.waitUntil("three reasons") { seen.value.count >= 3 }
        #expect(seen.value == [.videoStalled, .connectionLost, .sessionEnded])
        #expect(s.lastStopReason == .sessionEnded)
        collector.cancel()
    }
}
