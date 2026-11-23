import Foundation
import Testing
import DomeProtocol
@testable import DomeDemo

@Suite("Transport contract")
struct TransportTests {
    @Test func sendAndReceiveBeforeConnectThrow() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        await #expect(throws: TransportError.notConnected) { try await t.send(.text("{}\n")) }
        await #expect(throws: TransportError.notConnected) { _ = try await t.receive() }
        await #expect(throws: TransportError.notConnected) { try await t.ping() }
    }

    @Test func connectIsIdempotentAndAnyHostIsAccepted() async throws {
        let rig = Rig()
        for host in ["192.168.43.1", "demo.local", "::1", ""] {
            let t = rig.unit.makeTransport(host: host, port: ProtocolConstants.controlPort)
            try await t.connect()
            try await t.connect()
            try await t.ping()
            await t.close()
        }
        #expect(await rig.unit.connectionCounts().control == 0)
    }

    @Test func unknownPortFailsToConnect() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 80)
        await #expect(throws: TransportError.self) { try await t.connect() }
    }

    @Test func receiveAfterCloseThrowsForever() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        await t.close()
        for _ in 0..<3 {
            await #expect(throws: TransportError.self) { _ = try await t.receive() }
        }
        await t.close() // idempotent
        await #expect(throws: TransportError.self) { try await t.send(.text("{}\n")) }
        await #expect(throws: TransportError.self) { try await t.ping() }
        await #expect(throws: TransportError.self) { try await t.connect() } // single use
    }

    @Test func closeMakesAPendingReceiveThrow() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        let pending = Task { () -> Bool in
            do { _ = try await t.receive(); return false } catch { return true }
        }
        await ManualClock.settle()
        await t.close()
        #expect(await pending.value)
    }

    @Test func cancellingAPendingReceiveEndsItWithoutClosing() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        let pending = Task { () -> Bool in
            do { _ = try await t.receive(); return false } catch is CancellationError { return true } catch { return false }
        }
        await ManualClock.settle()
        pending.cancel()
        #expect(await pending.value)
        try await t.ping() // still open
        await t.close()
    }

    @Test func pingIsAnsweredImmediately() async throws {
        let rig = Rig()
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        try await t.ping()
        try await t.ping()
        // A ping is not a command.
        #expect(await rig.unit.receivedCommands().isEmpty)
        await t.close()
    }

    @Test func unitClosingDeliversQueuedMessagesThenThrowsForever() async throws {
        let rig = Rig(directMode: false)
        let t = rig.unit.makeTransport(host: "x", port: 8887)
        try await t.connect()
        // Unknown client in local mode: a 401 reply, then the unit closes.
        try await t.send(.text(RobotCommand.grantAccess(uuid: "stranger", deviceName: "x").wireText(seq: 1)))
        guard case .text(let text) = try await t.receive() else { Issue.record("expected text"); return }
        let parsed = InboundMessage.parse(frame: text)
        guard case .response(let r) = parsed.first else { Issue.record("expected response"); return }
        #expect(r.resultCode == 401)
        for _ in 0..<3 {
            await #expect(throws: TransportError.self) { _ = try await t.receive() }
        }
        await #expect(throws: TransportError.self) { try await t.send(.text("{}\n")) }
        await #expect(throws: TransportError.self) { try await t.ping() }
        #expect(await rig.unit.connectionCounts().control == 0)
    }

    @Test func eachTransportIsIndependent() async throws {
        let rig = Rig()
        let a = try await Client.control(rig.unit)
        let b = try await Client.control(rig.unit)
        try await a.login()
        #expect(await rig.unit.connectionCounts().control == 2)
        await b.close()
        #expect(await rig.unit.connectionCounts().control == 1)
        try await a.send(.userControl(enable: true)) // a unaffected
        await a.close()
    }

    @Test func textFramesWithSeveralLinesAreAllHandled() async throws {
        let rig = Rig()
        let c = try await Client.control(rig.unit)
        let frame = RobotCommand.grantAccess(uuid: testIdentity.uuid, deviceName: "p").wireText(seq: 1)
            + RobotCommand.userControl(enable: true).wireText(seq: nil)
        try await c.sendRaw(frame)
        _ = await c.response(cmd: "grantAccess", seq: 1)
        #expect(await rig.unit.isControlEnabled())
        #expect(await rig.unit.receivedCommands() == [frame]) // logged as one received frame
        await c.close()
    }
}
