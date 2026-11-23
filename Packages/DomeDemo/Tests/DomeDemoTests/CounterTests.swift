import Foundation
import Testing
import DomeProtocol
@testable import DomeDemo

/// Unit-side counters for connection attempts and authenticated control sockets.
@Suite("Counters")
struct CounterTests {
    static let other = ClientIdentity(uuid: "99999999-8888-4777-8666-555555555555", deviceName: "Other phone")

    @Test func controlAttemptsCountEveryConnectIncludingRefusedOnesButNotTheCamera() async throws {
        let rig = Rig()
        #expect(await rig.unit.controlConnectionAttempts() == 0)
        let c = try await Client.control(rig.unit)
        #expect(await rig.unit.controlConnectionAttempts() == 1)
        let cam = try await Client.camera(rig.unit)
        #expect(await rig.unit.controlConnectionAttempts() == 1)

        await rig.unit.inject(.refuseConnections)
        let refused = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        await #expect(throws: TransportError.self) { try await refused.connect() }
        #expect(await rig.unit.controlConnectionAttempts() == 2)
        await rig.unit.clearFaults()

        await rig.unit.inject(.rateLimitConnections)
        let limited = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        await #expect(throws: TransportError.self) { try await limited.connect() }
        let admitted = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        try await admitted.connect()
        #expect(await rig.unit.controlConnectionAttempts() == 4)
        await rig.unit.clearFaults()

        await rig.unit.powerOff()
        let off = rig.unit.makeTransport(host: "x", port: ProtocolConstants.controlPort)
        await #expect(throws: TransportError.self) { try await off.connect() }
        #expect(await rig.unit.controlConnectionAttempts() == 5)
        // Unreachable ports are not control sockets.
        let wrongPort = rig.unit.makeTransport(host: "x", port: 1234)
        await #expect(throws: TransportError.self) { try await wrongPort.connect() }
        #expect(await rig.unit.controlConnectionAttempts() == 5)
        await admitted.close()
        await c.close()
        await cam.close()
    }

    @Test func authenticatedSocketsCountOnlyAcceptedGrantsAndFollowCloses() async throws {
        let rig = Rig(directMode: true)
        let plain = try await Client.control(rig.unit)
        #expect(await rig.unit.authenticatedControlSockets() == 0, "connected but not authenticated")
        let a = try await rig.loggedInClient()
        #expect(await rig.unit.authenticatedControlSockets() == 1)
        let b = try await Client.control(rig.unit)
        try await b.login(Self.other)
        #expect(await rig.unit.authenticatedControlSockets() == 2)
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 2)
        await a.close()
        #expect(await eventually { await rig.unit.authenticatedControlSockets() == 1 })
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 2, "the high-water mark is kept")
        await rig.unit.inject(.dropControl)
        #expect(await eventually { await rig.unit.authenticatedControlSockets() == 0 })
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 2)
        await b.close()
        await plain.close()
    }

    @Test func refusedGrantsAndUnauthenticatedQueriesAreNotCounted() async throws {
        let rig = Rig(directMode: false, paired: [testIdentity])
        let stranger = try await Client.control(rig.unit)
        let r = try await stranger.request(.grantAccess(uuid: Self.other.uuid, deviceName: Self.other.deviceName))
        #expect(r.resultCode == ProtocolConstants.resultUnauthorized)
        let query = try await Client.control(rig.unit)
        try await query.send(.pairedList)
        #expect(await eventually { await query.inbox.endError != nil })
        #expect(await rig.unit.authenticatedControlSockets() == 0)
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 0)
        #expect(await rig.unit.controlConnectionAttempts() == 2)
        await stranger.close()
        await query.close()
    }

    @Test func aSecondSocketWithTheSameUUIDReplacesTheFirstInTheCount() async throws {
        let rig = Rig(directMode: true)
        let first = try await rig.loggedInClient()
        let second = try await rig.loggedInClient()
        #expect(await eventually { await first.inbox.endError != nil })
        #expect(await rig.unit.authenticatedControlSockets() == 1)
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 1)

        await rig.unit.setSecondSocketDropsFirst(false)
        let third = try await rig.loggedInClient()
        #expect(await rig.unit.authenticatedControlSockets() == 2)
        #expect(await rig.unit.maxConcurrentAuthenticatedControlSockets() == 2)
        await second.close()
        await third.close()
        await first.close()
    }
}
