import Foundation
import Testing
import DomeProtocol
@testable import DomeDemo

@Suite("Pairing and authentication")
struct PairingTests {
    @Test func directModeAcceptsAnUnknownClientAndRemembersIt() async throws {
        let rig = Rig()
        let c = try await Client.control(rig.unit)
        let r = try await c.request(.grantAccess(uuid: testIdentity.uuid, deviceName: "Test phone"))
        #expect(r.resultCode == 0)
        #expect(r.seq == 1)
        #expect(r.cmd == "grantAccess")
        #expect(r.robot?.name == "Demo unit")
        #expect(r.robot?.uuid == DemoUnit.defaultUUID)
        #expect(r.robot?.error == "NO ERROR")
        #expect(r.robot?.mode == 2)
        #expect(await rig.unit.pairedClients() == [PairedClient(uuid: testIdentity.uuid, deviceName: "Test phone")])
        await c.close()
    }

    @Test func localModeRejectsAnUnknownClientWith401AndCloses() async throws {
        let rig = Rig(directMode: false)
        let c = try await Client.control(rig.unit)
        let r = try await c.request(.grantAccess(uuid: "stranger", deviceName: "x"))
        #expect(r.resultCode == 401)
        #expect(r.seq == 1)
        #expect(r.robot == nil)
        #expect(await eventually { await c.inbox.endError != nil })
        #expect(await rig.unit.pairedClients().isEmpty)
        // The reply has exactly the documented shape.
        let text = await c.inbox.texts.first
        let obj = try JSONDecoder().decode([String: JSONValue].self, from: Data(try #require(text).utf8))
        #expect(obj == ["seq": .int(1), "resultCode": .int(401), "cmd": .string("grantAccess")])
    }

    @Test func localModeAcceptsAPairedClient() async throws {
        let rig = Rig(directMode: false, paired: [testIdentity])
        let c = try await Client.control(rig.unit)
        let r = try await c.login()
        #expect(r.isOK)
        await c.close()
    }

    @Test func pairWindowAcceptsNewClientsForThirtySecondsOnly() async throws {
        let rig = Rig(directMode: false)
        await rig.unit.inject(.openPairWindow)
        #expect(await rig.unit.isPairWindowOpen())
        await rig.advance(.seconds(29))
        let a = try await Client.control(rig.unit)
        #expect(try await a.login().isOK)

        await rig.advance(.seconds(1))
        #expect(await !rig.unit.isPairWindowOpen())
        let b = try await Client.control(rig.unit)
        let denied = try await b.request(.grantAccess(uuid: "latecomer", deviceName: "late"))
        #expect(denied.resultCode == 401)
        // The client admitted during the window stays paired.
        let again = try await Client.control(rig.unit)
        #expect(try await again.login().isOK)
        #expect(await rig.unit.pairedClients().map(\.uuid) == [testIdentity.uuid])
    }

    @Test func grantAccessWithoutUUIDGives301() async throws {
        let rig = Rig()
        let c = try await Client.control(rig.unit)
        let r = try await c.request(.grantAccess(uuid: "", deviceName: "x"))
        #expect(r.resultCode == 301)
        #expect(await eventually { await c.inbox.endError != nil })
    }

    @Test func twoClientsCanBeConnectedAtOnce() async throws {
        let rig = Rig()
        let a = try await Client.control(rig.unit)
        let b = try await Client.control(rig.unit)
        #expect(try await a.login(testIdentity).isOK)
        #expect(try await b.login(ClientIdentity(uuid: "other", deviceName: "Other")).isOK)
        #expect(await rig.unit.pairedClients().count == 2)
        #expect(await rig.unit.connectionCounts().control == 2)
    }

    @Test func unauthenticatedPairedListGivesOneGinThenCloses() async throws {
        let rig = Rig(directMode: false)
        let c = try await Client.control(rig.unit)
        try await c.send(.pairedList)
        #expect(await eventually { await c.inbox.endError != nil })
        let states = await c.inbox.states
        #expect(states.count == 1)
        #expect(states.first?.name == "Demo unit")
        #expect(await c.inbox.responses.isEmpty)
        #expect(await rig.unit.pairedClients().isEmpty)
    }

    @Test func unauthenticatedClientCannotControlOrChangeAnything() async throws {
        let rig = Rig(directMode: false)
        let c = try await Client.control(rig.unit)
        try await c.send(.userControl(enable: true))
        try await c.send(.mute(enable: true))
        try await c.send(.mode(ActionMode.dance.rawValue))
        await ManualClock.settle()
        #expect(await !rig.unit.isControlEnabled())
        #expect(await rig.unit.currentState().mute == false)
        #expect(await !rig.unit.isInAction())
        #expect(await c.inbox.messages.isEmpty)
        #expect(await rig.unit.receivedCommands().count == 3) // still logged
    }

    @Test func authenticatedPairedListUnpairAndGetWifiList() async throws {
        let other = ClientIdentity(uuid: "other-uuid", deviceName: "Other phone")
        let rig = Rig(directMode: false, paired: [testIdentity, other])
        let c = try await Client.control(rig.unit)
        try await c.login()

        let list = try await c.request(.pairedList)
        #expect(list.isOK)
        #expect(list.pairedClients == [PairedClient(uuid: testIdentity.uuid, deviceName: "Test phone"),
                                       PairedClient(uuid: "other-uuid", deviceName: "Other phone")])

        let afterOne = try await c.request(.unpair(uuid: "other-uuid"))
        #expect(afterOne.pairedClients?.map(\.uuid) == [testIdentity.uuid])

        let wifi = try await c.request(.getWifiList)
        #expect(wifi.isOK)
        #expect(wifi.wifiList?.isEmpty == false)
        #expect(wifi.currentSSID == "Demo Wi-Fi")

        let afterAll = try await c.request(.unpair(uuid: nil))
        #expect(afterAll.pairedClients == [])
        #expect(await rig.unit.pairedClients().isEmpty)
        // The explicit JSON null really went over the wire.
        #expect(await rig.unit.receivedCommands().last?.contains("\"uuid\":null") == true)
    }

    @Test func connectWifiChecksItsInputs() async throws {
        let rig = Rig(directMode: true)
        let c = try await Client.control(rig.unit)
        try await c.login()
        #expect(try await c.request(.connectWifi(ssid: "Demo Wi-Fi", password: "short")).resultCode == 412)
        #expect(try await c.request(.connectWifi(ssid: "Nowhere", password: "longenough")).resultCode == 414)
        #expect(try await c.request(.connectWifi(ssid: "Demo Wi-Fi", password: "longenough")).resultCode == 0)
        // Now on the home network: the unit is in local mode.
        #expect(rig.unit.beacon.apMode == false)
        #expect(try await c.request(.connectWifi(ssid: "Demo Wi-Fi", password: "longenough")).resultCode == 411)
    }
}

@Suite("Motion model")
struct MotionTests {
    @Test func movesAreIgnoredUntilUserControlIsSent() async throws {
        let rig = Rig()
        let c = try await Client.control(rig.unit)
        try await c.login(takeControl: false)
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isDomeTurning())
        try await c.send(.userControl(enable: true))
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isDomeTurning())
    }

    @Test func aStreamOfMovesKeepsDrivingTrueAndSilenceMakesItFalse() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        for _ in 0..<20 {
            try await c.send(.move(power: 60, angle: 0))
            #expect(await rig.unit.isDriving())
            await rig.advance(.milliseconds(300))
            #expect(await rig.unit.isDriving())
        }
        await rig.advance(.milliseconds(299))
        #expect(await rig.unit.isDriving())
        await rig.advance(.milliseconds(1)) // exactly the 600 ms silence timeout
        #expect(await !rig.unit.isDriving())
        // Still false later, and a new move starts it again.
        await rig.advance(.seconds(3))
        #expect(await !rig.unit.isDriving())
        try await c.send(.move(power: 60, angle: 90))
        #expect(await rig.unit.isDriving())
    }

    @Test func powerZeroStopsAtOnce() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 80, angle: -90))
        #expect(await rig.unit.isDriving())
        try await c.send(.stop)
        #expect(await !rig.unit.isDriving())
    }

    @Test func silenceTimeoutIsConfigurable() async throws {
        let rig = Rig(silenceTimeout: .seconds(2))
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 50, angle: 0))
        await rig.advance(.milliseconds(1999))
        #expect(await rig.unit.isDriving())
        await rig.advance(.milliseconds(1))
        #expect(await !rig.unit.isDriving())
        await rig.unit.setSilenceTimeout(.milliseconds(100))
        try await c.send(.move(power: 50, angle: 0))
        await rig.advance(.milliseconds(100))
        #expect(await !rig.unit.isDriving())
    }

    @Test func domeFollowsTheSameRulesWithHeadDir() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        for _ in 0..<5 {
            try await c.send(.headDir(-1))
            await rig.advance(.milliseconds(200))
            #expect(await rig.unit.isDomeTurning())
        }
        #expect(await !rig.unit.isDriving()) // the dome is not the wheels
        await rig.advance(.milliseconds(400))
        #expect(await !rig.unit.isDomeTurning())
        try await c.send(.headDir(1))
        #expect(await rig.unit.isDomeTurning())
        try await c.send(.headStop)
        #expect(await !rig.unit.isDomeTurning())
    }

    @Test func manualControlLapsesTwelveSecondsAfterTheLastUserControl() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        #expect(await rig.unit.isControlEnabled())
        await rig.advance(.seconds(11))
        try await c.send(.userControl(enable: true)) // keep-alive restarts the 12 s
        await rig.advance(.seconds(11))
        #expect(await rig.unit.isControlEnabled())
        try await c.send(.move(power: 100, angle: 0))
        #expect(await rig.unit.isDriving())
        await rig.advance(.seconds(1))
        #expect(await !rig.unit.isControlEnabled())
        // Lapsed: moves and head-dir are ignored.
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isDomeTurning())
        // They are still logged.
        #expect(await rig.unit.moveTimestamps().count == 2)
        try await c.send(.userControl(enable: true))
        try await c.send(.move(power: 100, angle: 0))
        #expect(await rig.unit.isDriving())
    }

    // Changed on purpose (R2 review, "simulators are more forgiving"): this test used to be
    // userControlFalseReleasesControlAndStopsMotion and asserted that user_control false cleared
    // wheels and dome. The contract does not say that, and the real unit does not do it.
    @Test func userControlFalseReleasesControlButLeavesMotionRunning() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        try await c.send(.userControl(enable: false))
        #expect(await !rig.unit.isControlEnabled())
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isDomeTurning())
    }

    @Test func moveTimestampsRecordWhenEachMoveArrived() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        for _ in 0..<4 {
            try await c.send(.move(power: 40, angle: 0))
            await rig.advance(.milliseconds(300))
        }
        let times = await rig.unit.moveTimestamps()
        #expect(times.count == 4)
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        #expect(gaps.allSatisfy { $0 == .milliseconds(300) })
        #expect(await rig.unit.headDirTimestamps().isEmpty)
    }

    @Test func movesCarryNoSeqAndAreLoggedVerbatim() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 70, angle: 45))
        let last = try #require(await rig.unit.receivedCommands().last)
        #expect(last == "{\"angle\":45,\"cmd\":\"move\",\"power\":70}\n")
        #expect(await rig.unit.commandLog().last?.seq == nil)
    }

    @Test func pausingTheMotionPoseFollowsTheMoves() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        // Dome right for 0.4 s at 45 deg/s.
        try await c.send(.headDir(1))
        await rig.advance(.milliseconds(200))
        try await c.send(.headDir(1))
        await rig.advance(.milliseconds(200))
        try await c.send(.headStop)
        let pose = await rig.unit.cameraPose()
        #expect(abs(pose.domeDegrees - 18) < 0.01)
        // Forward at full power for 1 s.
        try await c.send(.move(power: 100, angle: 0))
        await rig.advance(.milliseconds(300))
        try await c.send(.move(power: 100, angle: 0))
        await rig.advance(.milliseconds(300))
        try await c.send(.move(power: 100, angle: 0))
        await rig.advance(.milliseconds(400))
        try await c.send(.stop)
        let after = await rig.unit.cameraPose()
        #expect(abs(after.forward - 1.0) < 0.01)
        #expect(abs(after.lateral) < 0.01)
    }
}

@Suite("Modes and actions")
struct ModeTests {
    struct Expectation: Sendable, CustomTestStringConvertible {
        let mode: ActionMode
        var testDescription: String { mode.key }
    }

    static let all = ActionMode.allCases.map(Expectation.init)

    static func flags(_ s: RobotState) -> (arm: Bool, saber: Bool, short: Bool, long: Bool, projector: Int) {
        (s.arm ?? false, s.lightsaber ?? false, s.shortLCD ?? false, s.longLCD ?? false, s.projector ?? 0)
    }

    static func expectedFlags(_ mode: ActionMode) -> (arm: Bool, saber: Bool, short: Bool, long: Bool, projector: Int) {
        (mode == .utilityArm, mode == .propArm, mode == .shortLCD, mode == .longLCD,
         mode == .projector1 ? 1 : (mode == .projector2 ? 2 : 0))
    }

    @Test(arguments: all) func everyModeSetsItsStateEmitsGinAndClearsAfterItsDuration(_ e: Expectation) async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()

        try await c.send(.mode(e.mode.rawValue))
        #expect(await eventually { await c.inbox.states.last?.mode == e.mode.rawValue })
        let started = try #require(await c.inbox.states.last)
        #expect(Self.flags(started) == Self.expectedFlags(e.mode))
        #expect(await rig.unit.isInAction())
        #expect(await rig.unit.isTravellingInAction() == e.mode.movesUnit)
        #expect(await rig.unit.currentActions() == [e.mode])

        // One millisecond short of the duration it is still running (periodic gins, if any, still show it).
        let duration = e.mode.defaultDuration
        await rig.advance(duration - .milliseconds(1))
        #expect(await rig.unit.isInAction())
        #expect(await rig.unit.currentState().mode == e.mode.rawValue)
        #expect(await c.inbox.states.allSatisfy { $0.mode == e.mode.rawValue })

        await rig.advance(.milliseconds(1))
        #expect(await eventually { await c.inbox.states.last?.mode == 2 })
        let finished = try #require(await c.inbox.states.last)
        #expect(Self.flags(finished) == (false, false, false, false, 0))
        #expect(await !rig.unit.isInAction())
        #expect(await rig.unit.currentState().projector == 0)
    }

    @Test func modeZeroStopsActionsAndMotion() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.mode(ActionMode.patrol.rawValue))
        try await c.send(.mode(ActionMode.propArm.rawValue))
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        #expect(await rig.unit.isTravellingInAction())
        #expect(await eventually { await c.inbox.states.last?.lightsaber == true })
        try await c.send(.stopAction)
        #expect(await eventually { await c.inbox.states.last?.mode == 2 })
        #expect(await !rig.unit.isInAction())
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isDomeTurning())
        let s = try #require(await c.inbox.states.last)
        #expect(Self.flags(s) == (false, false, false, false, 0))
        // Nothing fires later for the cancelled actions: only the periodic gin, still idle.
        await rig.advance(.seconds(60))
        #expect(await eventually { await c.inbox.states.count >= 3 })
        #expect(await c.inbox.states.suffix(2).allSatisfy { $0.mode == 2 })
    }

    @Test func aNewTravellingActionReplacesTheOldOneButPeripheralsRunAlongside() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.mode(ActionMode.patrol.rawValue))
        try await c.send(.mode(ActionMode.longLCD.rawValue))
        #expect(await rig.unit.currentActions() == [.patrol, .longLCD])
        try await c.send(.mode(ActionMode.dance.rawValue))
        #expect(await rig.unit.currentActions() == [.longLCD, .dance])
        try await c.send(.mode(ActionMode.projector1.rawValue))
        try await c.send(.mode(ActionMode.projector2.rawValue))
        let s = await rig.unit.currentState()
        #expect(s.projector == 2)
        #expect(s.longLCD == true)
        await rig.advance(.seconds(1)) // long LCD done
        #expect(await rig.unit.currentState().longLCD == false)
        #expect(await rig.unit.currentState().mode == ActionMode.projector2.rawValue)
    }

    @Test func playSoundAndUnknownModesAreIgnored() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        let before = await c.inbox.messages.count
        try await c.send(.playSound(id: 3, interrupt: true))
        try await c.send(.mode(99))
        try await c.send(.raw(["cmd": .string("flux_capacitor")]))
        await ManualClock.settle()
        #expect(await c.inbox.messages.count == before)
        #expect(await !rig.unit.isInAction())
        #expect(await rig.unit.receivedCommands().count >= 5) // still logged
    }

    @Test func peripheralSettingsUpdateStateAndReplyWithResultCodeZero() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        for (command, check): (RobotCommand, @Sendable (RobotState) -> Bool) in [
            (.mute(enable: true), { $0.mute == true }),
            (.faceDetection(enable: true), { $0.faceDetection == true }),
            (.voiceRecognition(enable: true), { $0.voiceRecognition == true }),
            (.changeName("Scout"), { $0.name == "Scout" }),
        ] {
            let before = await c.inbox.states.count
            let r = try await c.request(command)
            #expect(r.resultCode == 0)
            #expect(await check(rig.unit.currentState()), "\(command.name)")
            #expect(await eventually { await c.inbox.states.count > before })
            #expect(check(try #require(await c.inbox.states.last)), "gin after \(command.name)")
        }
        #expect(rig.unit.beacon.name == "Scout")
        let off = try await c.request(.mute(enable: false))
        #expect(off.isOK)
        #expect(await rig.unit.currentState().mute == false)
    }

    @Test func changeNameRejectsBadLengths() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        #expect(try await c.request(.changeName("")).resultCode != 0)
        #expect(try await c.request(.changeName(String(repeating: "x", count: 17))).resultCode != 0)
        #expect(try await c.request(.changeName(String(repeating: "x", count: 16))).resultCode == 0)
        #expect(await rig.unit.currentState().name == String(repeating: "x", count: 16))
    }
}

@Suite("State frames, battery, power")
struct StateTests {
    @Test func ginEveryTenSecondsWithIncreasingTimestamps() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        let before = await c.inbox.states.count
        await rig.advance(.milliseconds(9999))
        #expect(await c.inbox.states.count == before)
        await rig.advance(.milliseconds(1))
        #expect(await eventually { await c.inbox.states.count == before + 1 })
        await rig.advance(.seconds(25))
        #expect(await eventually { await c.inbox.states.count == before + 3 })
        let stamps = await c.inbox.states.compactMap(\.timestamp)
        #expect(stamps.count == before + 3)
        #expect(zip(stamps, stamps.dropFirst()).allSatisfy { $0 < $1 })
        let granted = try #require(await c.inbox.responses.first?.robot?.timestamp)
        #expect(stamps.allSatisfy { $0 > granted })
    }

    @Test func timestampsIncreaseEvenForFramesInTheSameInstant() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        for id in [5, 15, 16, 17] { try await c.send(.mode(id)) }
        #expect(await eventually { await c.inbox.states.count == 4 })
        let stamps = await c.inbox.states.compactMap(\.timestamp)
        #expect(zip(stamps, stamps.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func noGinIsSentToAClientThatIsNotLoggedIn() async throws {
        let rig = Rig(directMode: false)
        let c = try await Client.control(rig.unit)
        await rig.advance(.seconds(30))
        #expect(await c.inbox.messages.isEmpty)
    }

    @Test func batteryDrainsSlowly() async throws {
        let rig = Rig()
        let start = try #require(await rig.unit.currentState().battery)
        #expect(start == 92)
        await rig.advance(.seconds(59))
        #expect(await rig.unit.currentState().battery == start)
        await rig.advance(.seconds(1))
        #expect(await rig.unit.currentState().battery == start - 1)
        await rig.advance(.seconds(600))
        #expect(await rig.unit.currentState().battery == start - 11)
        #expect(await rig.unit.currentState().charging == .notCharging)
    }

    @Test func batteryChangeShowsUpInTheNextGin() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        await rig.advance(.seconds(60))
        #expect(await eventually { await c.inbox.states.last?.battery == 91 })
    }

    @Test func powerOffRepliesThenClosesEverythingAndRefusesUntilPoweredOn() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        let cam = try await Client.camera(rig.unit)
        let r = try await c.request(.powerOff)
        #expect(r.resultCode == 0)
        #expect(await eventually { await c.inbox.endError != nil })
        #expect(await eventually { await cam.inbox.endError != nil })
        #expect(await !rig.unit.isPoweredOn())
        #expect(await rig.unit.connectionCounts() == (0, 0))
        let again = rig.unit.makeTransport(host: "x", port: 8887)
        await #expect(throws: TransportError.self) { try await again.connect() }
        let cameraAgain = rig.unit.makeTransport(host: "x", port: 12121)
        await #expect(throws: TransportError.self) { try await cameraAgain.connect() }

        await rig.unit.powerOn()
        let back = try await Client.control(rig.unit)
        #expect(try await back.login().isOK) // paired list survived
        #expect(await rig.unit.currentState().mode == 2)
    }

    @Test func powerOffClearsMotionAndActions() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.mode(ActionMode.dance.rawValue))
        await rig.unit.powerOff()
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isInAction())
    }

    @Test func receivedCommandsAreKeptOldestFirstWithTimestamps() async throws {
        let rig = Rig()
        let c = try await Client.control(rig.unit)
        try await c.login(takeControl: false)
        await rig.advance(.seconds(2))
        try await c.send(.userControl(enable: true))
        let log = await rig.unit.commandLog()
        #expect(log.map(\.command) == ["grantAccess", "user_control"])
        #expect(log.map(\.seq) == [1, 2])
        #expect(log[1].at - log[0].at == .seconds(2))
        let texts = await rig.unit.receivedCommands()
        #expect(texts == log.map(\.text))
        #expect(texts[0] == RobotCommand.grantAccess(uuid: testIdentity.uuid, deviceName: "Test phone").wireText(seq: 1))
    }

    @Test func manyTasksCanUseTheUnitAtOnce() async throws {
        let rig = Rig()
        let clients = try await withThrowingTaskGroup(of: Client.self) { group in
            for i in 0..<8 {
                group.addTask {
                    let c = try await Client.control(rig.unit, host: "10.0.0.\(i)")
                    try await c.login(ClientIdentity(uuid: "client-\(i)", deviceName: "c\(i)"))
                    return c
                }
            }
            return try await group.reduce(into: [Client]()) { $0.append($1) }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for c in clients {
                group.addTask {
                    for n in 0..<25 {
                        try await c.send(.move(power: 10 + n, angle: n))
                        try await c.send(.headDir(n % 3 - 1))
                        _ = await rig.unit.isDriving()
                        _ = await rig.unit.currentState()
                    }
                }
            }
            try await group.waitForAll()
        }
        let log = await rig.unit.commandLog()
        let expectedCount = 16 + 400 // grantAccess + user_control per client, then 50 each
        #expect(log.count == expectedCount)
        #expect(await rig.unit.pairedClients().count == 8)
        for c in clients { await c.close() }
        #expect(await rig.unit.connectionCounts() == (0, 0))
    }
}
