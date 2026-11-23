import Foundation
import Testing
import DomeProtocol
import DomeSession
import DomeDemo
import DomeVideo
import DomeDiscovery

/// Real RobotSession / VideoFeed / PairingCoordinator against the in-process DemoUnit, one
/// ManualClock for both sides. Every safety assertion is on the UNIT's state.
@Suite(.serialized)
struct IntegrationTests {

    // MARK: 1. Pair in direct mode, then connect in local mode

    @Test func pairInDirectModeThenConnectInLocalMode() async throws {
        let rig = Rig(paired: false, directMode: true)
        let pairing = PairingCoordinator(identity: Rig.me, transportFactory: rig.factory,
                                         hotspot: nil, scanner: NoScanner(), clock: rig.clock)
        let state = try await pairing.register(host: ProtocolConstants.directModeHost)
        #expect(state.uuid == DemoUnit.defaultUUID)
        #expect(await rig.unit.pairedClients().contains { $0.uuid == Rig.me.uuid })
        await rig.settle()
        #expect(rig.factory.openControl == 0, "pairing socket left open")

        await rig.unit.setDirectMode(false)
        await rig.connect()
        #expect(rig.session.connectionState == .connected)
        let robot = rig.session.robotState
        #expect(robot.uuid == DemoUnit.defaultUUID, "no robot state from the unit: \(robot)")
        #expect(robot.battery != nil)
        // The unit really accepted this identity on a local-mode socket.
        let grants = await rig.unit.frames().filter { $0.cmd == "grantAccess" }
        #expect(grants.count == 2)
        #expect(await rig.unit.authenticatedControlSockets() == 1)
        await rig.session.stop()
    }

    // MARK: 2. Holding the stick drives with no gaps; release stops within one interval

    @Test func heldStickDrivesWithoutGapsAndReleaseStops() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        #expect(await rig.unit.isDriving(), "first move did not reach the unit at once")
        let start = rig.now
        var gaps: [Duration] = []
        await rig.advance(.seconds(5)) {
            if await !rig.unit.isDriving() { gaps.append(rig.now - start) }
        }
        #expect(gaps.isEmpty, "unit stopped driving while the stick was held, at \(gaps.prefix(5))")
        let moves = await rig.unit.moveTimestamps().filter { $0 >= start }
        let spacing = zip(moves.dropFirst(), moves).map { $0 - $1 }
        #expect((spacing.max() ?? .zero) <= ProtocolConstants.moveInterval, "move spacing \(spacing.max() ?? .zero)")
        #expect(moves.count >= 16)

        s.setDrive(x: 0, y: 0)
        let stopped = await rig.advance(until: { await !rig.unit.isDriving() }, within: ProtocolConstants.moveInterval,
                                        step: .milliseconds(10))
        #expect(stopped != nil, "unit still driving one interval after release")
        #expect(await rig.unit.frames().last?.short == "move:0")
        await rig.advance(.seconds(3))
        #expect(await !rig.unit.isDriving())
        await s.stop()
    }

    // MARK: 3. Emergency stop with wheels, dome and patrol all running

    @Test func emergencyStopStopsEverythingAndStaysStoppedWhileStickHeld() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        try await s.runAction(.patrol)
        s.setDrive(x: 0.2, y: 1)
        s.setDome(direction: 1)
        await rig.advance(.seconds(1))
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isDomeTurning())
        #expect(await rig.unit.isTravellingInAction())

        await s.stopAll(reason: .emergencyStop)
        await rig.settle()
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isTravellingInAction())
        #expect(await !rig.unit.isDomeTurning())

        var violations: [String] = []
        var k = 0
        await rig.advance(.seconds(60), step: .milliseconds(100)) {
            // The finger is still on the stick and wobbling slightly; the dome button is still held.
            k += 1
            s.setDrive(x: 0.2 + Double(k % 3) * 0.01, y: 1)
            s.setDome(direction: 1)
            if await rig.unit.isMoving() { violations.append("\(rig.now): \(await rig.unit.motionSummary())") }
        }
        #expect(violations.isEmpty, "unit moved after the emergency stop: \(violations.prefix(3))")
        #expect(s.connectionState == .connected)
        await s.stop()
    }

    // MARK: 4. stop(): unit stopped, user_control false, restart does not move the unit

    @Test func stopLeavesUnitStoppedAndRestartDoesNotMoveIt() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        try await s.runAction(.patrol)
        s.setDrive(x: 0, y: 1)
        s.setDome(direction: -1)
        await rig.advance(.seconds(1))
        #expect(await rig.unit.isMoving())

        await s.stop()
        await rig.settle()
        #expect(s.connectionState == .idle)
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isTravellingInAction())
        #expect(await !rig.unit.isDomeTurning())
        let log = await rig.unit.frames()
        #expect(log.last?.short == "user_control:0", "last frame the unit saw: \(log.suffix(4).map(\.short))")
        #expect(await !rig.unit.isControlEnabled())
        #expect(rig.factory.openControl == 0)

        var violations: [String] = []
        await rig.advance(.seconds(60), step: .milliseconds(100)) {
            s.setDrive(x: 0, y: 1)          // still held
            if await rig.unit.isMoving() { violations.append("\(rig.now)") }
        }
        #expect(violations.isEmpty, "unit moved after stop(): \(violations.prefix(3))")

        // start() again with the stick still held: connects, does not move the unit.
        let before = await rig.unit.frames().count
        await rig.connect()
        await rig.advance(.seconds(5), step: .milliseconds(100)) {
            s.setDrive(x: 0, y: 1)
            s.setDome(direction: -1)
            if await rig.unit.isMoving() { violations.append("restart \(rig.now)") }
        }
        #expect(violations.isEmpty, "unit moved after start() with the stick held: \(violations.prefix(3))")
        let afterRestart = await rig.unit.frames().dropFirst(before)
        #expect(!afterRestart.contains { ($0.cmd == "move" && $0.power != 0) || ($0.cmd == "head-dir" && $0.dir != 0)
                                         || ($0.cmd == "mode" && $0.mode != 0) },
                "\(afterRestart.map(\.short))")
        // ... and works: release, press again.
        s.setDrive(x: 0, y: 0)
        s.setDome(direction: 0)
        await rig.advance(.milliseconds(100))
        s.setDrive(x: 0, y: 1)
        await rig.advance(.milliseconds(400))
        #expect(await rig.unit.isDriving(), "driving does not work after restart")
        s.setDrive(x: 0, y: 0)
        await rig.advance(.milliseconds(100))
        #expect(await !rig.unit.isDriving())
        await s.stop()
    }

    // MARK: 5. Unit drops the control socket while driving with patrol running

    @Test func socketDropWhileDrivingAndPatrollingLeavesUnitStoppedAfterReconnect() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        try await s.runAction(.patrol)
        s.setDrive(x: 0, y: 1)
        await rig.advance(.seconds(1))
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isTravellingInAction())

        let before = await rig.unit.frames().count
        await rig.unit.inject(.dropControl)
        await rig.waitUntil("reconnecting") {
            if case .reconnecting = s.connectionState { return true } else { return false }
        }
        // The stick stays held throughout; no other input.
        let took = await rig.advance(until: { s.connectionState == .connected }, within: .seconds(10))
        #expect(took != nil, "did not reconnect: \(s.connectionState)")
        await rig.settle()
        let summary = await rig.unit.motionSummary()
        #expect(await !rig.unit.isTravellingInAction(), "patrol still running after reconnect: \(summary)")
        #expect(await !rig.unit.isDriving())
        #expect(await rig.unit.currentActions().isEmpty)
        let newSocket = await rig.unit.frames().dropFirst(before).map(\.short)
        #expect(newSocket.contains("mode:0"), "\(newSocket)")

        var violations: [String] = []
        await rig.advance(.seconds(30), step: .milliseconds(100)) {
            s.setDrive(x: 0, y: 1)
            if await rig.unit.isMoving() { violations.append("\(rig.now)") }
        }
        #expect(violations.isEmpty, "unit moved after reconnect without a new press: \(violations.prefix(3))")
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 1)
        await s.stop()
    }

    // MARK: 6. Unknown identity in local mode

    @Test func unknownIdentityGoesUnauthorizedAndStopsTrying() async {
        let rig = Rig(paired: false, directMode: false)
        await rig.session.start()
        let s = rig.session
        let took = await rig.advance(until: { s.connectionState == .unauthorized }, within: .seconds(10))
        #expect(took != nil, "state \(s.connectionState)")
        await rig.advance(.seconds(60), step: .milliseconds(250))
        let grants = await rig.unit.frames().filter { $0.cmd == "grantAccess" }
        #expect(grants.count == 1, "grantAccess attempts on the unit: \(grants.count)")
        let attempts = await rig.unit.controlConnectionAttempts()
        #expect(attempts == 1, "connection attempts: \(attempts)")
        #expect(s.connectionState == .unauthorized)
        #expect(await rig.unit.connectionCounts().control == 0)
        await s.stop()
    }

    // MARK: 7. Rate-limited connections

    @Test func rateLimitedConnectionsStillConnectAndAttemptsAreBounded() async {
        let rig = Rig()
        await rig.unit.inject(.rateLimitConnections)
        await rig.connect()
        let firstAttempts = await rig.unit.controlConnectionAttempts()
        #expect(firstAttempts == 2, "attempts to first connect: \(firstAttempts)")
        await rig.advance(.seconds(60), step: .milliseconds(250))
        let laterAttempts = await rig.unit.controlConnectionAttempts()
        #expect(laterAttempts == 2, "attempts while connected: \(laterAttempts)")
        #expect(rig.session.connectionState == .connected)

        // A minute in which the unit drops us every 15 s, with the rate limit still on.
        let base = await rig.unit.controlConnectionAttempts()
        for _ in 0..<4 {
            await rig.unit.inject(.dropControl)
            await rig.advance(.seconds(15), step: .milliseconds(250))
        }
        let inMinute = await rig.unit.controlConnectionAttempts() - base
        #expect(inMinute >= 4 && inMinute <= 12, "connection attempts in one minute: \(inMinute)")
        #expect(rig.session.connectionState == .connected)
        await rig.session.stop()
    }

    // MARK: 8. Never two authenticated control sockets

    @Test func neverTwoAuthenticatedControlSockets() async {
        let rig = Rig()
        // Let duplicates survive on the unit so that one would be visible.
        await rig.unit.setSecondSocketDropsFirst(false)
        let s = rig.session
        var unitMax = 0
        func sample() async {
            unitMax = max(unitMax, await rig.unit.connectionCounts().control)
        }
        await rig.connect()
        s.setDrive(x: 0, y: 1)
        await rig.advance(.seconds(1), each: sample)

        await rig.unit.inject(.dropControl)
        await rig.advance(.seconds(3), each: sample)
        #expect(s.connectionState == .connected)

        await s.updateEndpoint(UnitEndpoint(host: "192.168.1.51"))
        await s.updateEndpoint(UnitEndpoint(host: "192.168.1.52"))
        await rig.advance(.seconds(3), each: sample)
        #expect(s.connectionState == .connected)

        for i in 0..<6 {
            let stopper = Task { await s.stop() }
            if i % 2 == 0 { await s.start() } else { await stopper.value; await s.start() }
            await s.updateEndpoint(UnitEndpoint(host: "192.168.1.\(60 + i)"))
            await rig.advance(.milliseconds(300), each: sample)
            await stopper.value
        }
        await rig.advance(.seconds(5), each: sample)
        #expect(s.connectionState == .connected)
        let maxAuth = await rig.unit.maxConcurrentAuthenticatedControlSockets()
        #expect(maxAuth == 1,
                "authenticated control sockets open at once: \(maxAuth)")
        #expect(rig.factory.maxOpenControl == 1, "control sockets open at once: \(rig.factory.maxOpenControl)")
        #expect(unitMax <= 1, "unit saw \(unitMax) control sockets at a sample point")
        await s.stop()
        await rig.settle()
        #expect(await rig.unit.connectionCounts().control == 0)
        #expect(await !rig.unit.isMoving())
    }

    // MARK: 9. Sequences: order, timing, cancel

    @Test func sequenceRunsInOrderWithTimingAndCancelStopsUnit() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let steps = [SequenceStep(kind: .sound, value: 1),
                     SequenceStep(kind: .mode, value: ActionMode.turnAround.rawValue),
                     SequenceStep(kind: .sound, value: 3, seconds: 2.5)]
        let before = await rig.unit.frames().count
        let t0 = rig.now
        try await s.runSequence(steps, loop: false)
        await rig.settle()
        var travellingDuringStep1 = false
        await rig.advance(.seconds(12), step: .milliseconds(100)) {
            let into = rig.now - t0
            if into > .seconds(2.5), into < .seconds(5.5), await rig.unit.isTravellingInAction() {
                travellingDuringStep1 = true
            }
        }
        let ran = await rig.unit.frames().dropFirst(before).filter { $0.cmd == "mode" || $0.cmd == "play_sound" }
        #expect(ran.map(\.short) == ["play_sound:1", "mode:\(ActionMode.turnAround.rawValue)", "play_sound:3"], "\(ran.map(\.short))")
        if ran.count == 3 {
            #expect(ran[0].at == t0)
            #expect(ran[1].at - ran[0].at == Duration.fromSecondsForTest(steps[0].effectiveSeconds), "\(ran[1].at - ran[0].at)")
            #expect(ran[2].at - ran[1].at == Duration.fromSecondsForTest(steps[1].effectiveSeconds), "\(ran[2].at - ran[1].at)")
        }
        #expect(travellingDuringStep1)

        // A looping travelling sequence, cancelled.
        try await s.runSequence([SequenceStep(kind: .mode, value: ActionMode.patrol.rawValue)], loop: true)
        await rig.advance(.seconds(5), step: .milliseconds(100))
        #expect(await rig.unit.isTravellingInAction())
        await s.cancelSequence()
        await rig.settle()
        #expect(await !rig.unit.isTravellingInAction())
        let mark = await rig.unit.frames().count
        await rig.advance(.seconds(70), step: .milliseconds(250)) {
            if await rig.unit.isMoving() { Issue.record("unit moving after cancelSequence at \(rig.now)") }
        }
        let later = await rig.unit.frames().dropFirst(mark).filter { $0.cmd == "mode" }
        #expect(later.isEmpty, "modes after cancel: \(later.map(\.short))")
        await s.stop()
    }

    // MARK: 10. Speed limit reaches the unit

    @Test func speedLimitIsReflectedInPowerReceived() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        func lastMove() async -> UnitFrame? { await rig.unit.frames().last { $0.cmd == "move" } }
        s.setSpeedLimit(0.5)
        s.setDrive(x: 0, y: 1)
        await rig.advance(.milliseconds(600))
        #expect(await lastMove()?.power == 50)
        s.setSpeedLimit(0.25)
        await rig.advance(.milliseconds(600))
        #expect(await lastMove()?.power == 25)
        s.setDrive(x: 1, y: 0)
        await rig.advance(.milliseconds(600))
        let m = await lastMove()
        #expect(m?.power == 25)
        #expect(m?.fields["angle"]?.intValue == 90)
        let mark = await rig.unit.frames().count
        s.setSpeedLimit(0.01)    // clamped to 0.1
        await rig.advance(.seconds(2))
        let powers = await rig.unit.frames().dropFirst(mark).filter { $0.cmd == "move" }.compactMap(\.power)
        #expect(powers.dropFirst().allSatisfy { $0 == 10 }, "\(powers)")
        #expect(powers.allSatisfy { $0 <= 25 }, "\(powers)")
        s.setDrive(x: 0, y: 0)
        await rig.settle()
        await s.stop()
    }

    // MARK: 11. Video: frames, stall, the app's stop on stall, second viewer

    @Test func videoFramesStallStopAndSecondViewer() async throws {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        let endpoint = UnitEndpoint(host: rig.unit.beacon.ip)
        let feed = VideoFeed(endpoint: endpoint, transportFactory: rig.factory, clock: rig.clock)
        let count = FrameCounter()
        let reader = Task { for await _ in feed.frames() { count.bump() } }
        await feed.start()
        await rig.advance(.seconds(1))
        #expect(feed.currentState == .streaming)
        let after1s = count.value
        #expect(after1s >= 5, "frames in 1 s: \(after1s)")

        // A second viewer is refused.
        let second = VideoFeed(endpoint: endpoint, transportFactory: rig.factory, clock: rig.clock)
        await second.start()
        let refused = await rig.advance(until: { second.currentState == .inUseElsewhere }, within: .seconds(2))
        #expect(refused != nil, "second viewer state \(second.currentState)")
        await rig.advance(.seconds(10), step: .milliseconds(250))
        #expect(second.currentState == .inUseElsewhere, "second viewer retried by itself")
        #expect(feed.currentState == .streaming)
        await second.stop()

        // Driving, then the camera stalls; the app stops the motors on .stalled.
        s.setDrive(x: 0, y: 1)
        await rig.advance(.milliseconds(500))
        #expect(await rig.unit.isDriving())
        await rig.unit.inject(.stallVideo)
        let stalledAfter = await rig.advance(until: { feed.currentState == .stalled }, within: .seconds(3),
                                             step: .milliseconds(20))
        #expect(stalledAfter != nil)
        if let t = stalledAfter { #expect(t <= .milliseconds(1100), "stalled after \(t)") }
        await s.stopAll(reason: .videoStalled)
        await rig.settle()
        #expect(await !rig.unit.isDriving())
        await rig.advance(.seconds(10), step: .milliseconds(100)) {
            s.setDrive(x: 0, y: 1)
            if await rig.unit.isMoving() { Issue.record("unit moving after the stall stop at \(rig.now)") }
        }
        #expect(await rig.unit.receivedOnCamera().isEmpty, "client sent on the camera socket")
        await feed.stop()
        reader.cancel()
        await s.stop()
    }

    // MARK: 12. The heartbeat keeps manual control alive

    @Test func heartbeatKeepsControlAliveForSixtySecondsOfDriving() async {
        let rig = Rig()
        await rig.connect()
        let s = rig.session
        s.setDrive(x: 0, y: 1)
        await rig.settle()
        let start = rig.now
        var lapses: [Duration] = []
        await rig.advance(.seconds(60), step: .milliseconds(100)) {
            let ok = await rig.unit.isDriving()
            let ctl = await rig.unit.isControlEnabled()
            if !(ok && ctl) { lapses.append(rig.now - start) }
        }
        #expect(lapses.isEmpty, "driving or control lapsed at \(lapses.prefix(5))")
        let beats = await rig.unit.frames().filter { $0.cmd == "user_control" && $0.enable == true && $0.at > start }
        #expect(beats.count >= 19 && beats.count <= 21, "heartbeats in 60 s: \(beats.count)")
        s.setDrive(x: 0, y: 0)
        await rig.settle()
        #expect(await !rig.unit.isDriving())
        await s.stop()
    }

    /// Control of the model: without a heartbeat the unit really does lapse after 12 s and
    /// ignores move, so the 60 s result above depends on the session's heartbeat.
    @Test func unitLapsesWithoutHeartbeat() async throws {
        let clock = ManualClock()
        let unit = DemoUnit(clock: clock, paired: [Rig.me])
        let t = unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        try await t.connect()
        try await t.send(.text(RobotCommand.grantAccess(uuid: Rig.me.uuid, deviceName: "raw").wireText(seq: 1)))
        try await t.send(.text(RobotCommand.userControl(enable: true).wireText(seq: 2)))
        var drivingAt: [Bool] = []
        for _ in 0..<50 {   // 15 s, move every 300 ms
            try await t.send(.text(RobotCommand.move(power: 60, angle: 0).wireText(seq: nil)))
            await clock.advance(by: .milliseconds(300))
            drivingAt.append(await unit.isDriving())
        }
        #expect(drivingAt.prefix(38).allSatisfy { $0 })
        #expect(drivingAt.suffix(8).allSatisfy { !$0 }, "unit did not lapse without heartbeat")
        await t.close()
    }
}

final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

extension Duration {
    static func fromSecondsForTest(_ s: Double) -> Duration { .milliseconds(Int((s * 1000).rounded())) }
}
