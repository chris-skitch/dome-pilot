import Foundation
import Testing
import DomeProtocol
@testable import DomeSession

@Suite(.serialized)
struct SessionTests {

    // 1
    @Test func handshakeSendsGrantThenUserControlAndHeadStop() async {
        let h = Harness()
        await h.connect()
        let frames = h.factory.frames(on: 0)
        #expect(frames.map(\.cmd) == ["grantAccess", "user_control", "head-dir"])
        #expect(frames[0].fields["uuid"]?.stringValue == Harness.identity.uuid)
        #expect(frames[0].fields["device_name"]?.stringValue == Harness.identity.deviceName)
        #expect(frames[1].enable == true)
        #expect(frames[2].dir == 0)
        #expect(h.session.robotState.timestamp == 1000)
        let states = h.session.logEntries().filter { $0.direction == .note && $0.text.hasPrefix("state: ") }.map(\.text)
        #expect(states == ["state: connecting", "state: authenticating", "state: connected"])
        await h.session.stop()
    }

    // 2
    @Test func moveHasNoSeqAndSeqNeverResets() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        h.session.setDome(direction: 1)
        await h.quiesce()
        try? await h.session.send(.playSound(id: 3, interrupt: true))
        await h.advance(by: .milliseconds(700))
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.quiesce()
        await h.advance(by: .seconds(1))
        await h.waitUntil("reconnected") { h.session.connectionState == .connected }
        await h.quiesce()
        try? await h.session.send(.mode(13))
        await h.advance(by: .seconds(4))

        let frames = h.factory.frames
        #expect(h.factory.transportCount == 2)
        for f in frames where f.isDrive { #expect(!f.hasSeq, "drive frame with seq: \(f.text)") }
        let seqs = frames.filter { !$0.isDrive }.map { $0.seq ?? -1 }
        #expect(seqs.allSatisfy { $0 > 0 })
        #expect(seqs == seqs.sorted() && Set(seqs).count == seqs.count, "\(seqs)")
        #expect(seqs.first == 1)
        let secondGrant = frames.first { $0.transport == 1 && $0.cmd == "grantAccess" }
        #expect((secondGrant?.seq ?? 0) > 3)
        await h.session.stop()
    }

    // 3
    @Test func heldDriveRepeatsEvery300msThenOneStop() async {
        let h = Harness()
        await h.connect()
        let t0 = h.clock.now.offset
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.session.isDriving)
        await h.advance(by: .seconds(3))
        let held = h.moves
        #expect(held.count == 11, "\(held.map(\.ms))")
        for (i, f) in held.enumerated() {
            #expect(f.time == t0 + .milliseconds(300 * i), "frame \(i) at \(f.ms)")
            #expect(f.power == 100 && f.angle == 0)
        }
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()
        await h.advance(by: .seconds(3))
        let after = Array(h.moves.dropFirst(held.count))
        #expect(after.count == 1)
        #expect(after.first?.power == 0)
        #expect(after.first?.time == t0 + .seconds(3))
        #expect(!h.session.isDriving)
        await h.session.stop()
    }

    // 4
    @Test func heldDomeRepeatsEvery200msThenOneStop() async {
        let h = Harness()
        await h.connect()
        let before = h.heads.count   // the handshake head-dir 0
        let t0 = h.clock.now.offset
        h.session.setDome(direction: -1)
        await h.quiesce()
        await h.advance(by: .seconds(2))
        let held = Array(h.heads.dropFirst(before))
        #expect(held.count == 11, "\(held.map(\.ms))")
        for (i, f) in held.enumerated() {
            #expect(f.time == t0 + .milliseconds(200 * i))
            #expect(f.dir == -1)
        }
        h.session.setDome(direction: 0)
        await h.quiesce()
        await h.advance(by: .seconds(2))
        let after = Array(h.heads.dropFirst(before + held.count))
        #expect(after.map(\.dir) == [0])
        #expect(h.moves.isEmpty)
        await h.session.stop()
    }

    // 5
    @Test func speedLimitAppliedAndCannotBeBypassed() async throws {
        let h = Harness()
        await h.connect()
        h.session.setSpeedLimit(0.5)
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.moves.last?.power == 50)
        h.session.setSpeedLimit(0.01)   // clamps to 0.1
        await h.advance(by: .milliseconds(300))
        #expect(h.moves.last?.power == 10)
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()

        let count = h.factory.frameCount
        await #expect(throws: SessionError.useDriveAPI) { try await h.session.send(.move(power: 100, angle: 0)) }
        await #expect(throws: SessionError.useDriveAPI) { try await h.session.send(.headDir(1)) }
        await #expect(throws: SessionError.useDriveAPI) {
            try await h.session.send(.raw(["cmd": .string("move"), "power": .int(100), "angle": .int(0)]))
        }
        await #expect(throws: SessionError.useDriveAPI) {
            try await h.session.send(.raw(["cmd": .string("head-dir"), "dir": .int(1)]))
        }
        await #expect(throws: SessionError.useDriveAPI) {
            _ = try await h.session.request(.move(power: 100, angle: 0), timeout: nil)
        }
        for name in ProtocolConstants.forbiddenRawCommands {
            await #expect(throws: SessionError.forbidden) { try await h.session.send(.raw(["cmd": .string(name)])) }
        }
        #expect(h.factory.frameCount == count)
        await h.session.stop()
    }

    // 6
    @Test func rapidInputEndingReleasedLeavesSessionSilent() async {
        let h = Harness()
        await h.connect()
        for round in 0..<20 {
            for i in 0..<200 {
                let a = Double((i * 37 + round) % 360) * .pi / 180
                h.session.setDrive(x: sin(a), y: cos(a))
            }
            h.session.setDrive(x: 0, y: 0)
            await h.quiesce()
            let count = h.moves.count
            await h.advance(by: .seconds(1), step: .milliseconds(50))
            #expect(h.moves.count == count, "moves continued after release in round \(round)")
            if let last = h.moves.last { #expect(last.power == 0) }
        }
        // Same from another thread, concurrently with the loop.
        let s = h.session
        await Task.detached {
            for i in 0..<5000 { s.setDrive(x: 0, y: i % 2 == 0 ? 1 : 0.5) }
            s.setDrive(x: 0, y: 0)
        }.value
        await h.quiesce()
        let count = h.moves.count
        await h.advance(by: .seconds(1), step: .milliseconds(50))
        #expect(h.moves.count == count)
        if let last = h.moves.last { #expect(last.power == 0) }
        #expect(!h.session.isDriving)
        await h.session.stop()
    }

    // 7
    @Test func stopAllIsFinalEvenWhenATickIsDue() async {
        let h = Harness()
        await h.connect()
        for k in 0..<12 {
            h.session.setDrive(x: 0, y: 0)
            h.session.setDome(direction: 0)
            await h.quiesce()
            h.session.setDrive(x: 0.3, y: 0.9)
            h.session.setDome(direction: 1)
            await h.quiesce()
            await h.advance(by: .milliseconds(290 + (k % 3) * 300))
            // A move tick (300 ms) and a dome tick (200/400 ms) fall inside this advance.
            async let stop: Void = h.session.stopAll(reason: k % 2 == 0 ? .emergencyStop : .appBackgrounded)
            await h.clock.advance(by: .milliseconds(10))
            await stop
            await h.quiesce()
            let stopIndex = h.factory.frameCount
            let relevant = h.factory.frames.prefix(stopIndex).filter { $0.isDrive || $0.cmd == "mode" }
            let tail = relevant.suffix(k % 2 == 0 ? 3 : 2).map { "\($0.cmd):\($0.power ?? $0.dir ?? $0.mode ?? -9)" }
            if k % 2 == 0 {
                #expect(tail == ["move:0", "head-dir:0", "mode:0"], "round \(k): \(tail)")
            } else {
                #expect(tail == ["move:0", "head-dir:0"], "round \(k): \(tail)")
            }
            // Still holding both: nothing more may be sent.
            await h.advance(by: .seconds(1), step: .milliseconds(50))
            let later = h.factory.frames(after: stopIndex).filter { $0.isDrive || $0.cmd == "mode" }
            #expect(later.isEmpty, "round \(k): \(later.map(\.text))")
        }
        await h.session.stop()
    }

    @Test func emergencyStopSendsAllThreeAndIsSafeWhenDisconnected() async {
        let h = Harness()
        await h.session.stopAll(reason: .emergencyStop)   // not connected: no crash, nothing sent
        #expect(h.factory.frameCount == 0)
        await h.connect()
        let n = h.factory.frameCount
        await h.session.stopAll(reason: .emergencyStop)
        let sent = h.factory.frames(after: n).map(\.cmd)
        #expect(sent == ["move", "head-dir", "mode"])
        #expect(h.factory.frames.last?.mode == 0)
        #expect(h.session.logEntries().contains { $0.text == "stop: emergencyStop" })
        // Concurrent and repeated stops are safe and the session can drive again.
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<5 { g.addTask { await h.session.stopAll(reason: .controllerDisconnected) } }
        }
        await h.quiesce()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.moves.last?.power == 100)
        await h.session.stop()
    }

    // 8
    @Test func heldStickDoesNotResumeAfterStopAll() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        h.session.setDome(direction: 1)
        await h.quiesce()
        await h.session.stopAll(reason: .appBackgrounded)
        let n = h.factory.frameCount
        h.session.setDrive(x: 0.2, y: 1)   // stick still held, moving a bit
        await h.advance(by: .seconds(2))
        #expect(h.factory.frames(after: n).filter(\.isDrive).isEmpty)
        #expect(!h.session.isDriving)
        // Release: still silent (nothing to stop).
        h.session.setDrive(x: 0, y: 0)
        h.session.setDome(direction: 0)
        await h.advance(by: .seconds(1))
        #expect(h.factory.frames(after: n).filter(\.isDrive).isEmpty)
        // Press again: drives.
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.factory.frames(after: n).filter { $0.cmd == "move" }.map(\.power) == [100])
        await h.session.stop()
    }

    @Test func heldStickDoesNotResumeAfterReconnect() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        h.session.setDome(direction: 1)
        await h.quiesce()
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.advance(by: .seconds(1))
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        await h.advance(by: .seconds(2))
        // Changed for review R2 finding 4: drive and dome were held when the socket dropped,
        // so the stop is owed and goes first on the new connection (it used to be skipped).
        let handshake = h.factory.frames(on: 1)
        #expect(handshake.map(\.cmd) == ["grantAccess", "move", "head-dir", "mode", "user_control", "move", "head-dir"])
        #expect(handshake.dropFirst().allSatisfy { ($0.power ?? $0.dir ?? $0.mode ?? 0) == 0 })
        let n1 = handshake.count
        // Release, then press: drives on the new connection.
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()
        #expect(h.factory.frames(on: 1).dropFirst(n1).filter { $0.cmd == "move" }.isEmpty)
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.factory.frames(on: 1).dropFirst(n1).filter { $0.cmd == "move" }.map(\.power) == [100])
        // The dome is still held from before: still inert.
        #expect(h.factory.frames(on: 1).filter { $0.cmd == "head-dir" && $0.dir != 0 }.isEmpty)
        await h.session.stop()
    }

    // 9
    @Test func connectionLossWhileDriving() async throws {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        h.session.setDome(direction: 1)
        await h.advance(by: .milliseconds(500))
        let result = Box<Result<CommandResponse, SessionError>?>(nil)
        let s = h.session
        Task {
            do { result.value = .success(try await s.request(.mute(enable: true), timeout: nil)) }
            catch let e as SessionError { result.value = .failure(e) }
            catch {}
        }
        await h.quiesce()
        h.factory.current.closeFromUnit()
        await h.waitUntil("request failed") { result.value != nil }
        #expect(result.value == .failure(.notConnected))
        await h.waitReconnecting()
        #expect(!h.session.isDriving)
        #expect(h.factory.transports[0].isClosed)
        let onFirst = h.factory.frames(on: 0).count
        await h.advance(by: .seconds(1))
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        await h.advance(by: .seconds(2))
        #expect(h.factory.frames(on: 0).count == onFirst)
        // Changed for review R2 finding 4: the stop that could not be sent is owed and goes first.
        #expect(h.factory.frames(on: 1).short
                == ["grantAccess:-9", "move:0", "head-dir:0", "mode:0", "user_control:1", "move:0", "head-dir:0"])
        #expect(h.factory.transports.allSatisfy { $0.maxConcurrentReceives <= 1 })
        await h.session.stop()
    }

    // 10
    @Test func pingFailureIsConnectionLoss() async {
        let h = Harness { $0.pingMode = .fail }
        await h.connect()
        await h.advance(by: .milliseconds(3990))
        #expect(h.session.connectionState == .connected)
        await h.advance(by: .milliseconds(10))
        await h.waitReconnecting()
        #expect(h.factory.transports[0].isClosed)
        await h.session.stop()
    }

    @Test func onePingAtATimeAndTwentySecondTimeout() async {
        let h = Harness { $0.pingMode = .hang }
        await h.connect()
        await h.advance(by: .seconds(23), step: .milliseconds(100))
        #expect(h.session.connectionState == .connected)
        #expect(h.factory.transports[0].pingsStarted == 1)
        #expect(h.factory.transports[0].maxConcurrentPings == 1)
        await h.advance(by: .seconds(1), step: .milliseconds(100))
        await h.waitReconnecting()
        await h.session.stop()
    }

    @Test func healthyPingsEveryFourSeconds() async {
        let h = Harness()
        await h.connect()
        await h.advance(by: .seconds(12), step: .milliseconds(100))
        #expect(h.factory.transports[0].pingsStarted == 3)
        #expect(h.factory.transports[0].maxConcurrentPings == 1)
        #expect(h.session.connectionState == .connected)
        await h.session.stop()
    }

    // 11
    @Test func requestMatchingOnCmdAndSeq() async throws {
        let h = Harness()
        await h.connect()
        let result = Box<CommandResponse?>(nil)
        let s = h.session
        Task { result.value = try? await s.request(.mute(enable: true), timeout: nil) }
        await h.quiesce()
        let frame = try #require(h.factory.frames.last { $0.cmd == "mute" })
        let seq = try #require(frame.seq)
        h.factory.current.push(json: ["cmd": .string("mute"), "seq": .int(seq + 100), "resultCode": .int(0)])
        h.factory.current.push(json: ["cmd": .string("face_detection"), "seq": .int(seq), "resultCode": .int(0)])
        await h.quiesce()
        #expect(result.value == nil)
        h.factory.current.push(json: ["cmd": .string("mute"), "seq": .int(seq), "resultCode": .int(0)])
        await h.waitUntil("reply") { result.value != nil }
        #expect(result.value?.seq == seq)
        await h.session.stop()
    }

    @Test func requestTimeoutsAndResultMapping() async throws {
        let h = Harness()
        let s = h.session
        await #expect(throws: SessionError.notConnected) { _ = try await s.request(.pairedList, timeout: nil) }
        await h.connect()

        func run(_ cmd: RobotCommand) -> Box<Result<CommandResponse, SessionError>?> {
            let box = Box<Result<CommandResponse, SessionError>?>(nil)
            Task {
                do { box.value = .success(try await s.request(cmd, timeout: nil)) }
                catch let e as SessionError { box.value = .failure(e) }
                catch {}
            }
            return box
        }

        let short = run(.changeName("Unit"))
        await h.quiesce()
        await h.advance(by: .milliseconds(9990), step: .milliseconds(500))
        #expect(short.value == nil)
        await h.advance(by: .milliseconds(10))
        await h.waitUntil("timeout") { short.value != nil }
        #expect(short.value == .failure(.timedOut))

        let long = run(.connectWifi(ssid: "Home", password: "password1"))
        await h.quiesce()
        await h.advance(by: .seconds(29), step: .milliseconds(500))
        #expect(long.value == nil)
        await h.advance(by: .seconds(1), step: .milliseconds(500))
        await h.waitUntil("long timeout") { long.value != nil }
        #expect(long.value == .failure(.timedOut))

        let unauthorized = run(.pairedList)
        await h.quiesce()
        var seq = try #require(h.factory.frames.last { $0.cmd == "paired_list" }?.seq)
        h.factory.current.push(json: ["cmd": .string("paired_list"), "seq": .int(seq), "resultCode": .int(401)])
        await h.waitUntil("401") { unauthorized.value != nil }
        #expect(unauthorized.value == .failure(.unauthorized))

        let rejected = run(.changeName("Another"))
        await h.quiesce()
        seq = try #require(h.factory.frames.last { $0.cmd == "change_name" }?.seq)
        h.factory.current.push(json: ["cmd": .string("change_name"), "seq": .int(seq), "resultCode": .int(412)])
        await h.waitUntil("412") { rejected.value != nil }
        #expect(rejected.value == .failure(.rejected(resultCode: 412)))

        let custom = Box<Result<CommandResponse, SessionError>?>(nil)
        Task {
            do { custom.value = .success(try await s.request(.pairedList, timeout: .seconds(2))) }
            catch let e as SessionError { custom.value = .failure(e) }
            catch {}
        }
        await h.quiesce()
        await h.advance(by: .seconds(2), step: .milliseconds(100))
        await h.waitUntil("custom timeout") { custom.value != nil }
        #expect(custom.value == .failure(.timedOut))
        await h.session.stop()
    }

    // 12
    @Test func unauthorizedGrantStopsRetrying() async {
        let h = Harness { $0.grantCode = 401 }
        await h.session.start()
        await h.waitUntil("unauthorized") { h.session.connectionState == .unauthorized }
        await h.advance(by: .seconds(60), step: .milliseconds(500))
        #expect(h.factory.transportCount == 1)
        #expect(h.session.connectionState == .unauthorized)
        // start() again tries once more.
        h.factory.grantCode = 0
        await h.session.start()
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        #expect(h.factory.transportCount == 2)
        await h.session.stop()
    }

    @Test func reconnectBackoffOneTwoFourThenFive() async {
        let h = Harness()
        await h.connect()
        h.factory.connectFails = true
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.quiesce()
        let lostAt = h.clock.now.offset
        var attemptTimes: [Duration] = []
        var seen = h.factory.transportCount
        for _ in 0..<(30_000 / 100) {
            await h.advance(by: .milliseconds(100))
            if h.factory.transportCount != seen {
                seen = h.factory.transportCount
                attemptTimes.append(h.clock.now.offset - lostAt)
            }
        }
        let secs = attemptTimes.map { Int($0.components.seconds) }
        #expect(Array(secs.prefix(6)) == [1, 3, 7, 12, 17, 22], "\(secs)")
        if case .reconnecting(let attempt) = h.session.connectionState { #expect(attempt >= 6) } else {
            Issue.record("not reconnecting")
        }
        h.factory.connectFails = false
        await h.advance(by: .seconds(5), step: .milliseconds(100))
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        await h.session.stop()
    }

    // 13
    @Test func staleStateFramesDroppedAndStreamYieldsCurrentFirst() async {
        let h = Harness()
        await h.connect()
        func gin(_ ts: Int, battery: Int) {
            h.factory.current.push(json: ["cmd": .string("gin"),
                                          "robot": .object(["timestamp": .int(ts), "battery": .int(battery)])])
        }
        gin(2000, battery: 50)
        await h.waitUntil("state 2000") { h.session.robotState.timestamp == 2000 }
        gin(1500, battery: 10)
        await h.quiesce()
        #expect(h.session.robotState.battery == 50)
        #expect(h.session.robotState.timestamp == 2000)
        gin(3000, battery: 40)
        await h.waitUntil("state 3000") { h.session.robotState.timestamp == 3000 }
        #expect(h.session.robotState.battery == 40)
        var iterator = h.session.robotStates().makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.battery == 40)
        #expect(first?.timestamp == 3000)
        await h.session.stop()
    }

    // 14
    @Test func sequenceRunsInOrderWithWaitsAndProgress() async throws {
        let h = Harness()
        await h.connect()
        let progress = Box<[Int?]>([])
        let stream = h.session.sequenceProgress()
        let collector = Task { for await p in stream { progress.mutate { $0.append(p) } } }
        await h.quiesce()
        let steps = [
            SequenceStep(kind: .mode, value: ActionMode.frontLED.rawValue, seconds: 2),
            SequenceStep(kind: .sound, value: 2),
            SequenceStep(kind: .mode, value: ActionMode.shakeHead.rawValue),
        ]
        let t0 = h.clock.now.offset
        try await h.session.runSequence(steps, loop: false)
        await h.quiesce()
        await h.advance(by: .seconds(9), step: .milliseconds(100))
        let sent = h.factory.frames.filter { $0.time >= t0 && ["mode", "play_sound"].contains($0.cmd) }
        #expect(sent.map { "\($0.cmd):\($0.mode ?? $0.fields["sound_id"]?.intValue ?? -1)" }
                == ["mode:13", "play_sound:2", "mode:15"])
        #expect(sent.map { $0.time - t0 } == [.zero, .seconds(2), .seconds(3)], "\(sent.map { $0.ms - Int(t0.components.seconds) * 1000 })")
        #expect(progress.value == [nil, 0, 1, 2, nil], "\(progress.value)")
        collector.cancel()
        await h.session.stop()
    }

    @Test func loopingSequenceCancelledByCancelSequenceAndStopAll() async throws {
        let h = Harness()
        await h.connect()
        let steps = [SequenceStep(kind: .sound, value: 2), SequenceStep(kind: .sound, value: 3)]   // 1 s each
        let t0 = h.clock.now.offset
        try await h.session.runSequence(steps, loop: true)
        await h.quiesce()
        await h.advance(by: .milliseconds(4500), step: .milliseconds(100))
        let sounds = h.factory.frames.filter { $0.cmd == "play_sound" }
        #expect(sounds.map { $0.time - t0 } == [.zero, .seconds(1), .seconds(2), .seconds(3), .seconds(4)])
        #expect(sounds.map { $0.fields["sound_id"]?.intValue } == [2, 3, 2, 3, 2])
        await h.session.cancelSequence()
        #expect(h.factory.frames.last?.cmd == "mode")
        #expect(h.factory.frames.last?.mode == 0)
        let n = h.factory.frameCount
        await h.advance(by: .seconds(5), step: .milliseconds(100))
        #expect(h.factory.frames(after: n).filter { $0.cmd == "play_sound" }.isEmpty)
        await h.session.cancelSequence()   // nothing running: sends nothing
        #expect(h.factory.frames(after: n).filter { $0.cmd == "mode" }.isEmpty)

        // stopAll cancels a running sequence and sends mode 0, whatever the reason.
        try await h.session.runSequence(steps, loop: true)
        await h.advance(by: .milliseconds(1500), step: .milliseconds(100))
        await h.session.stopAll(reason: .released)
        #expect(Array(h.factory.frames.suffix(3).map(\.cmd)) == ["move", "head-dir", "mode"])
        let m = h.factory.frameCount
        await h.advance(by: .seconds(5), step: .milliseconds(100))
        #expect(h.factory.frames(after: m).filter { $0.cmd == "play_sound" }.isEmpty)

        // Connection loss cancels it too; nothing resumes after reconnect.
        try await h.session.runSequence(steps, loop: true)
        await h.advance(by: .milliseconds(500), step: .milliseconds(100))
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        await h.advance(by: .seconds(1))
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        await h.advance(by: .seconds(5), step: .milliseconds(100))
        // Changed for review R2 finding 4: nothing resumes, but the owed mode 0 is sent first,
        // because the sequence may still be running on the unit.
        #expect(h.factory.frames(on: 1).filter { $0.cmd == "play_sound" }.isEmpty)
        #expect(h.factory.frames(on: 1).filter { $0.cmd == "mode" }.map(\.mode) == [0])
        #expect(h.factory.frames(on: 1).map(\.cmd).prefix(4) == ["grantAccess", "move", "head-dir", "mode"])
        var it = h.session.sequenceProgress().makeAsyncIterator()
        #expect(await it.next() == .some(nil))
        await h.session.stop()
    }

    @Test func runActionThenStopSendsModeZeroOnlyWhileActionMayRun() async throws {
        let h = Harness()
        await h.connect()
        try await h.session.runAction(.dance)   // 23 s
        await h.advance(by: .seconds(5), step: .milliseconds(100))
        await h.session.stopAll(reason: .released)
        #expect(Array(h.factory.frames.suffix(3).map(\.cmd)) == ["move", "head-dir", "mode"])
        // After mode 0 nothing is running: a plain stop sends no mode 0.
        let n = h.factory.frameCount
        await h.session.stopAll(reason: .released)
        #expect(h.factory.frames(after: n).map(\.cmd) == ["move", "head-dir"])
        // An action long finished: no mode 0 either.
        try await h.session.runAction(.frontLED)
        await h.advance(by: .seconds(10), step: .milliseconds(500))
        let m = h.factory.frameCount
        await h.session.stopAll(reason: .videoStalled)
        #expect(h.factory.frames(after: m).map(\.cmd) == ["move", "head-dir"])
        await h.session.stop()
    }

    // 15
    @Test func projectorRule() async throws {
        let h = Harness { $0.grantRobot = ["timestamp": .int(1000), "projector": .int(1), "voice_recognition": .bool(true)] }
        await h.connect()
        var n = h.factory.frameCount
        try await h.session.runAction(.projector1)
        #expect(h.factory.frames(after: n).isEmpty)
        try await h.session.runAction(.dance)   // not a projector mode: sent regardless
        #expect(h.factory.frames(after: n).map(\.mode) == [ActionMode.dance.rawValue])

        h.factory.current.push(json: ["cmd": .string("gin"), "robot": .object(
            ["timestamp": .int(2000), "projector": .int(0), "voice_recognition": .bool(true)])])
        await h.waitUntil("projector off") { h.session.robotState.projector == 0 }
        n = h.factory.frameCount
        try await h.session.runAction(.projector2)
        let sent = h.factory.frames(after: n)
        #expect(sent.map(\.cmd) == ["voice_recognition", "mode"])
        #expect(sent.first?.enable == false)
        #expect(sent.last?.mode == ActionMode.projector2.rawValue)
        await h.advance(by: .milliseconds(9900), step: .milliseconds(100))
        #expect(h.factory.frames(after: n).filter { $0.cmd == "voice_recognition" }.count == 1)
        await h.advance(by: .milliseconds(100))
        let voice = h.factory.frames(after: n).filter { $0.cmd == "voice_recognition" }
        #expect(voice.map(\.enable) == [false, true])

        h.factory.current.push(json: ["cmd": .string("gin"), "robot": .object(
            ["timestamp": .int(3000), "projector": .int(0), "voice_recognition": .bool(false)])])
        await h.waitUntil("voice off") { h.session.robotState.voiceRecognition == false }
        n = h.factory.frameCount
        try await h.session.runAction(.projector1)
        #expect(h.factory.frames(after: n).map(\.cmd) == ["mode"])
        await h.session.stop()
    }

    // 16
    @Test func stopThenStartAndDoubleStop() async {
        let h = Harness()
        await h.session.stop()   // never started
        #expect(h.session.connectionState == .idle)
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        await h.session.stop()
        #expect(h.session.connectionState == .idle)
        let tail = h.factory.frames(on: 0).suffix(3).map(\.cmd)
        #expect(tail == ["move", "head-dir", "user_control"])
        #expect(h.factory.frames(on: 0).last?.enable == false)
        #expect(h.factory.frames(on: 0).suffix(3).first?.power == 0)
        #expect(h.factory.transports[0].isClosed)
        let n = h.factory.frameCount
        await h.session.stop()
        #expect(h.factory.frameCount == n)
        await h.advance(by: .seconds(10), step: .milliseconds(100))
        #expect(h.factory.frameCount == n)
        #expect(h.factory.transportCount == 1)

        h.session.setDrive(x: 0, y: 0)
        await h.connect()
        #expect(h.factory.transportCount == 2)
        let lastSeqBefore = h.factory.frames(on: 0).compactMap(\.seq).max() ?? 0
        #expect((h.factory.frames(on: 1).first?.seq ?? 0) == lastSeqBefore + 1)
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        #expect(h.factory.frames(on: 1).last?.cmd == "move")
        await h.session.stop()
        await h.session.stop()
        #expect(h.session.connectionState == .idle)
    }

    @Test func stopWhileReconnectingAndWhileAuthenticating() async {
        let h = Harness { $0.connectFails = true }
        await h.session.start()
        await h.waitReconnecting()
        await h.session.stop()
        #expect(h.session.connectionState == .idle)
        await h.advance(by: .seconds(10), step: .milliseconds(500))
        #expect(h.factory.transportCount == 1)

        let g = Harness { $0.answerGrant = false }
        await g.session.start()
        await g.waitUntil("authenticating") { g.session.connectionState == .authenticating }
        await g.session.stop()
        #expect(g.session.connectionState == .idle)
        #expect(g.factory.frames.map(\.cmd) == ["grantAccess"])
    }

    @Test func grantTimeoutRetries() async {
        let h = Harness { $0.answerGrant = false }
        await h.session.start()
        await h.waitUntil("authenticating") { h.session.connectionState == .authenticating }
        await h.quiesce()
        await h.advance(by: .seconds(10), step: .milliseconds(500))
        await h.waitReconnecting()
        h.factory.answerGrant = true
        await h.advance(by: .seconds(1), step: .milliseconds(100))
        await h.waitUntil("connected") { h.session.connectionState == .connected }
        #expect(h.factory.transportCount == 2)
        await h.session.stop()
    }

    // 17
    @Test func userControlHeartbeatEveryThreeSecondsOnlyWhileConnected() async {
        let h = Harness()
        await h.connect()
        let t0 = h.clock.now.offset
        h.session.setDrive(x: 0, y: 1)
        await h.advance(by: .seconds(10), step: .milliseconds(50))
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()
        let uc = h.factory.frames.filter { $0.cmd == "user_control" }
        #expect(uc.map { $0.time - t0 } == [.zero, .seconds(3), .seconds(6), .seconds(9)])
        #expect(uc.allSatisfy { $0.enable == true })

        h.factory.connectFails = true
        h.factory.current.closeFromUnit()
        await h.waitReconnecting()
        let n = h.factory.frameCount
        await h.advance(by: .seconds(20), step: .milliseconds(100))
        #expect(h.factory.frameCount == n)
        await h.session.stop()
    }

    @Test func updateEndpointReconnectsToNewAddress() async {
        let h = Harness()
        await h.connect()
        await h.session.updateEndpoint(UnitEndpoint(host: "10.0.0.77"))
        await h.waitUntil("second transport") { h.factory.transportCount == 2 }
        await h.waitUntil("connected") {
            h.session.connectionState == .connected && h.factory.transportCount == 2
        }
        #expect(h.factory.transports[1].host == "10.0.0.77")
        #expect(h.factory.transports[1].port == ProtocolConstants.controlPort)
        #expect(h.factory.transports[0].isClosed)
        await h.session.stop()
    }

    @Test func logCollapsesRepeatedDriveFrames() async {
        let h = Harness()
        await h.connect()
        h.session.setDrive(x: 0, y: 1)
        await h.quiesce()
        await h.advance(by: .seconds(3))
        h.session.setDrive(x: 0, y: 0)
        await h.quiesce()
        let moveLines = h.session.logEntries().filter { $0.direction == .sent && $0.text.contains("\"move\"") }
        // 11 moves (0 … 3000 ms) + 1 stop were sent; the log shows 0, 1200 and 2400 ms, and the stop.
        #expect(moveLines.count == 4, "\(moveLines.map(\.text))")
        #expect(moveLines.last?.text.contains("\"power\":0") == true)
        #expect(h.session.logEntries().contains { $0.direction == .received && $0.text.contains("grantAccess") })
        var it = h.session.log().makeAsyncIterator()
        #expect(await it.next()?.id == h.session.logEntries().first?.id)
        await h.session.stop()
    }

    @Test func sendRequiresConnection() async {
        let h = Harness()
        await #expect(throws: SessionError.notConnected) { try await h.session.send(.playSound(id: 1, interrupt: true)) }
        await #expect(throws: SessionError.notConnected) { try await h.session.runAction(.dance) }
        await #expect(throws: SessionError.notConnected) {
            try await h.session.runSequence([SequenceStep(kind: .sound, value: 1)], loop: false)
        }
        h.session.setDrive(x: 0, y: 1)   // no connection: does nothing, never throws
        await h.quiesce()
        #expect(h.factory.frameCount == 0)
    }
}
