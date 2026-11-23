import Foundation
import Testing
import DomeProtocol
@testable import DomeDemo

@Suite("Faults")
struct FaultTests {
    @Test func dropControlClosesOpenControlSocketsOnceAndNewOnesWork() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        let other = try await rig.loggedInClient()
        let cam = try await Client.camera(rig.unit)
        await rig.unit.inject(.dropControl)
        #expect(await eventually { await c.inbox.endError != nil })
        #expect(await eventually { await other.inbox.endError != nil })
        await #expect(throws: TransportError.self) { try await c.send(.userControl(enable: true)) }
        await #expect(throws: TransportError.self) { try await c.transport.ping() }
        #expect(await rig.unit.connectionCounts() == (0, 1)) // the camera is untouched
        #expect(await cam.inbox.endError == nil)
        // It is a one-shot: the unit takes a fresh connection straight away.
        let again = try await rig.loggedInClient()
        #expect(await rig.unit.isControlEnabled())
        try await again.send(.move(power: 10, angle: 0))
    }

    @Test func dropControlDeliversWhatWasQueuedFirst() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        try await c.send(.mode(ActionMode.frontLED.rawValue))
        await rig.unit.inject(.dropControl)
        #expect(await eventually { await c.inbox.endError != nil })
        #expect(await c.inbox.states.last?.mode == ActionMode.frontLED.rawValue)
    }

    @Test func refuseConnectionsFailsNewConnectsOfBothSocketsAndClearFaultsRestores() async throws {
        let rig = Rig()
        let open = try await rig.loggedInClient()
        await rig.unit.inject(.refuseConnections)
        for port in [8887, 12121] {
            let t = rig.unit.makeTransport(host: "x", port: port)
            await #expect(throws: TransportError.self) { try await t.connect() }
        }
        try await open.send(.userControl(enable: true)) // an open socket carries on
        await rig.unit.clearFaults()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        await t.close()
    }

    @Test func unauthorizedRejectsEvenPairedClients() async throws {
        let rig = Rig(directMode: true, paired: [testIdentity])
        await rig.unit.inject(.unauthorized)
        let c = try await Client.control(rig.unit)
        let r = try await c.request(.grantAccess(uuid: testIdentity.uuid, deviceName: "Test phone"))
        #expect(r.resultCode == 401)
        #expect(await eventually { await c.inbox.endError != nil })
        await rig.unit.clearFaults()
        let ok = try await Client.control(rig.unit)
        #expect(try await ok.login().isOK)
    }

    @Test func slowRepliesDelaysRepliesOnTheClockButNotCommandsOrOrder() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        await rig.unit.inject(.slowReplies(.seconds(2)))
        let s1 = try #require(try await c.send(.mute(enable: true)))
        await rig.advance(.milliseconds(500))
        let s2 = try #require(try await c.send(.faceDetection(enable: true)))
        await ManualClock.settle()
        #expect(await c.inbox.responses.filter { $0.cmd != "grantAccess" }.isEmpty)
        // The command itself took effect at once.
        #expect(await rig.unit.currentState().mute == true)

        await rig.advance(.milliseconds(1499))
        #expect(await c.inbox.responses.filter { $0.cmd != "grantAccess" }.isEmpty)
        await rig.advance(.milliseconds(1))
        let first = await c.response(cmd: "mute", seq: s1)
        #expect(first?.resultCode == 0)
        #expect(await c.inbox.responses.filter { $0.cmd == "face_detection" }.isEmpty)
        await rig.advance(.milliseconds(500))
        #expect(await c.response(cmd: "face_detection", seq: s2)?.resultCode == 0)

        // Order is preserved when the delay is switched off with a reply still pending.
        let s3 = try #require(try await c.send(.voiceRecognition(enable: true)))
        await rig.unit.clearFaults()
        let s4 = try #require(try await c.send(.mute(enable: false)))
        await ManualClock.settle()
        #expect(await c.inbox.responses.filter { $0.seq == s4 }.isEmpty)
        await rig.advance(.seconds(2))
        let seqs = await c.inbox.responses.compactMap(\.seq)
        #expect(seqs.firstIndex(of: s3)! < seqs.firstIndex(of: s4)!)
    }

    @Test func slowRepliesAlsoDelaysThePong() async throws {
        let rig = Rig()
        await rig.unit.inject(.slowReplies(.seconds(5)))
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        await waitForSleepers(rig.clock) // the unit's own periodic state task
        let baseline = rig.clock.sleeperCount
        let ping = Task { () -> Bool in
            do { try await t.ping(); return true } catch { return false }
        }
        await waitForSleepers(rig.clock, atLeast: baseline + 1)
        await rig.advance(.milliseconds(4999))
        #expect(rig.clock.sleeperCount == baseline + 1)
        await rig.advance(.milliseconds(1))
        #expect(await ping.value)
    }

    @Test func slowRepliesDoNotHoldAClosingSocketOpenAfterClientClose() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        await rig.unit.inject(.slowReplies(.seconds(5)))
        try await c.send(.mute(enable: true))
        await c.close()
        await rig.advance(.seconds(6)) // pump is cancelled; nothing crashes, nothing is delivered
        #expect(await c.inbox.responses.filter { $0.cmd == "mute" }.isEmpty)
    }

    @Test func openPairWindowAdmitsNewClientsAndClearFaultsClosesIt() async throws {
        let rig = Rig(directMode: false)
        await rig.unit.inject(.openPairWindow)
        let a = try await Client.control(rig.unit)
        #expect(try await a.login().isOK)
        await rig.unit.clearFaults()
        #expect(await !rig.unit.isPairWindowOpen())
        let b = try await Client.control(rig.unit)
        #expect(try await b.request(.grantAccess(uuid: "x", deviceName: "x")).resultCode == 401)
    }

    @Test func faultsAreEquatable() {
        #expect(DemoFault.slowReplies(.seconds(1)) == .slowReplies(.seconds(1)))
        #expect(DemoFault.slowReplies(.seconds(1)) != .slowReplies(.seconds(2)))
        #expect(DemoFault.dropControl != .stallVideo)
    }
}
