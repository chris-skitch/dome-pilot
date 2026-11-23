import Foundation
import Testing
import DomeProtocol
@testable import DomeDemo

/// The unit must be no more forgiving than the contract and the real unit (R2 review).
@Suite("Fidelity to the real unit")
struct FidelityTests {
    private let other = ClientIdentity(uuid: "99999999-8888-7777-6666-555555555555", deviceName: "Other phone")

    // MARK: user_control false does not stop anything

    /// The "unsafe client" check: it sends move 100, then only user_control false. A correct
    /// client sends move 0 and head-dir 0 first, so this client must be seen still driving.
    @Test func unsafeClientThatOnlyReleasesControlIsStillDrivingUntilTheSilenceTimeout() async throws {
        let rig = Rig() // silence timeout 600 ms
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(1))
        try await c.send(.userControl(enable: false))
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isDomeTurning())
        await rig.advance(.milliseconds(599))
        #expect(await rig.unit.isDriving())
        #expect(await rig.unit.isDomeTurning())
        await rig.advance(.milliseconds(1))
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isDomeTurning())
    }

    @Test func movesAfterReleaseAreIgnoredSoALatePowerZeroDoesNotStopTheUnit() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.userControl(enable: false))
        try await c.send(.stop)            // too late: control is lapsed, so it is ignored
        try await c.send(.headStop)
        #expect(await rig.unit.isDriving())
        await rig.advance(.milliseconds(300))
        try await c.send(.move(power: 100, angle: 0)) // does not extend the motion either
        await rig.advance(.milliseconds(300))
        #expect(await !rig.unit.isDriving())
    }

    @Test func modeZeroStillEndsMotionAfterRelease() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.move(power: 100, angle: 0))
        try await c.send(.headDir(-1))
        try await c.send(.userControl(enable: false))
        try await c.send(.mode(0))
        #expect(await !rig.unit.isDriving())
        #expect(await !rig.unit.isDomeTurning())
    }

    // MARK: rateLimitConnections

    @Test func rateLimitRefusesEveryOtherControlConnectionAndClearFaultsRestores() async throws {
        let rig = Rig()
        await rig.unit.inject(.rateLimitConnections)
        var results: [Bool] = []
        for _ in 0..<6 {
            let t = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
            do { try await t.connect(); results.append(true) } catch { results.append(false) }
            await t.close()
        }
        #expect(results == [false, true, false, true, false, true])
        // The camera socket is not rate limited.
        let cam = rig.unit.makeTransport(host: "x", port: ProtocolConstants.videoPort)
        try await cam.connect()
        await cam.close()
        await rig.unit.clearFaults()
        for _ in 0..<4 {
            let t = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
            try await t.connect()
            await t.close()
        }
    }

    @Test func rateLimitedConnectFailsWithAClosedError() async throws {
        let rig = Rig()
        await rig.unit.inject(.rateLimitConnections)
        let t = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        await #expect(throws: TransportError.self) { try await t.connect() }
        #expect(await rig.unit.connectionCounts().control == 0)
    }

    @Test func rateLimitLeavesOpenSocketsAlone() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        await rig.unit.inject(.rateLimitConnections)
        try await c.send(.move(power: 10, angle: 0))
        #expect(await rig.unit.isDriving())
    }

    // MARK: second socket drops the first

    @Test func secondAuthenticatedSocketWithTheSameUUIDClosesTheFirst() async throws {
        let rig = Rig()
        let a = try await rig.loggedInClient()
        let b = try await Client.control(rig.unit)
        #expect(await rig.unit.connectionCounts().control == 2)
        try await b.login()
        #expect(await eventually { await a.inbox.endError != nil })
        await #expect(throws: TransportError.self) { try await a.send(.move(power: 10, angle: 0)) }
        #expect(await rig.unit.connectionCounts().control == 1)
        try await b.send(.userControl(enable: true)) // the newer socket is healthy
        #expect(await b.inbox.endError == nil)
    }

    @Test func aSocketThatHasNotAuthenticatedDoesNotDropTheFirst() async throws {
        let rig = Rig()
        let a = try await rig.loggedInClient()
        let b = try await Client.control(rig.unit)
        await rig.advance(.seconds(1))
        #expect(await a.inbox.endError == nil)
        #expect(await rig.unit.connectionCounts().control == 2)
        await b.close()
    }

    @Test func aDifferentUUIDDoesNotDropTheFirst() async throws {
        let rig = Rig()
        let a = try await rig.loggedInClient()
        let b = try await Client.control(rig.unit)
        try await b.login(other)
        #expect(await a.inbox.endError == nil)
        #expect(await rig.unit.connectionCounts().control == 2)
    }

    @Test func secondSocketDropsFirstCanBeSwitchedOff() async throws {
        let rig = Rig()
        await rig.unit.setSecondSocketDropsFirst(false)
        let a = try await rig.loggedInClient()
        _ = try await rig.loggedInClient()
        await rig.advance(.seconds(1))
        #expect(await a.inbox.endError == nil)
        #expect(await rig.unit.connectionCounts().control == 2)
        await rig.unit.setSecondSocketDropsFirst(true)
        _ = try await rig.loggedInClient()
        #expect(await eventually { await rig.unit.connectionCounts().control == 1 })
    }

    @Test func droppingTheFirstSocketDoesNotStopMotionByItself() async throws {
        let rig = Rig()
        let a = try await rig.loggedInClient()
        try await a.send(.move(power: 100, angle: 0))
        _ = try await rig.loggedInClient()
        #expect(await eventually { await a.inbox.endError != nil })
        #expect(await rig.unit.isDriving()) // only the silence timeout ends it
        await rig.advance(.milliseconds(600))
        #expect(await !rig.unit.isDriving())
    }

    // MARK: isTravellingInAction / isDriving

    @Test func travellingActionIsRunningUntilModeZeroOrItsDuration() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        #expect(await !rig.unit.isTravellingInAction())
        try await c.send(.mode(ActionMode.patrol.rawValue))
        #expect(await rig.unit.isTravellingInAction())
        #expect(await !rig.unit.isDriving()) // isDriving is move frames only
        await rig.advance(.milliseconds(29_999))
        #expect(await rig.unit.isTravellingInAction())
        await rig.advance(.milliseconds(1))
        #expect(await !rig.unit.isTravellingInAction())

        try await c.send(.mode(ActionMode.patrol.rawValue))
        await rig.advance(.seconds(5))
        #expect(await rig.unit.isTravellingInAction())
        try await c.send(.mode(0))
        #expect(await !rig.unit.isTravellingInAction())
    }

    @Test func nonTravellingActionsAreNotTravelling() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.mode(ActionMode.frontLED.rawValue))
        #expect(await rig.unit.isInAction())
        #expect(await !rig.unit.isTravellingInAction())
    }

    @Test func travellingActionSurvivesUserControlFalseAndSocketLoss() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.mode(ActionMode.patrol.rawValue))
        try await c.send(.userControl(enable: false))
        #expect(await rig.unit.isTravellingInAction())
        await rig.unit.inject(.dropControl)
        #expect(await rig.unit.isTravellingInAction())
    }
}
