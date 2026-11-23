import Foundation
import Testing
import DomeProtocol
@testable import DomeDiscovery

@Suite struct ProbeTests {
    @Test func successSendsOnePairedListAndCloses() async throws {
        let factory = FakeFactory { _, _ in
            (.succeed, { text in
                sentObject(text)["cmd"] == .string("paired_list")
                    ? [.text(ginFrame(uuid: "u-1", name: "Unit One"))] : []
            })
        }
        let found = await probeUnit(host: "10.0.0.7", transportFactory: factory)
        let unit = try #require(found)
        #expect(unit.uuid == "u-1")
        #expect(unit.name == "Unit One")
        #expect(unit.host == "10.0.0.7")
        #expect(unit.directMode == false)
        #expect(unit.source == .manual)
        #expect(factory.count == 1)
        #expect(factory.all[0].port == 8887)
        let transport = factory.all[0].transport
        #expect(await transport.sent == [RobotCommand.pairedList.wireText(seq: 1)])
        #expect(await transport.isClosed)
    }

    @Test func skipsUnrelatedFramesBeforeTheState() async throws {
        let factory = FakeFactory { _, _ in
            (.succeed, { _ in [.text("{\"cmd\":\"hello\"}\nnot json\n"), .text(ginFrame(uuid: "u-2", name: "B", apMode: true))] })
        }
        let unit = try #require(await probeUnit(host: "192.168.43.1", transportFactory: factory))
        #expect(unit.uuid == "u-2" && unit.directMode)
    }

    @Test func connectFailureGivesNil() async {
        let factory = FakeFactory { _, _ in (.fail, { _ in [] }) }
        #expect(await probeUnit(host: "10.0.0.8", transportFactory: factory) == nil)
        #expect(await factory.allClosed())
        #expect(factory.count == 1)   // never retries
    }

    @Test func connectTimeoutGivesNil() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.hang, { _ in [] }) }
        let box = ResultBox { await probeUnit(host: "10.0.0.9", transportFactory: factory, clock: clock) }
        #expect(await eventually { clock.sleeperCount == 1 })
        await clock.advance(by: .milliseconds(999))
        #expect(!box.isDone)
        await drive(clock) { box.isDone }
        #expect(clock.now.offset <= .seconds(2))
        if case .success(let unit)? = box.value { #expect(unit == nil) } else { Issue.record("no result") }
        #expect(await factory.allClosed())
    }

    @Test func resultCodeReplyGivesNil() async {
        let factory = FakeFactory { _, _ in (.succeed, { _ in [.text(reply("paired_list", seq: 1, code: 401))] }) }
        #expect(await probeUnit(host: "10.0.0.10", transportFactory: factory) == nil)
        #expect(await factory.allClosed())
    }

    @Test func binaryReplyGivesNil() async {
        let factory = FakeFactory { _, _ in (.succeed, { _ in [.data(Data([0xFF, 0xD8]))] }) }
        #expect(await probeUnit(host: "10.0.0.11", transportFactory: factory) == nil)
        #expect(await factory.allClosed())
    }

    @Test func socketClosedWithoutReplyGivesNil() async {
        let factory = FakeFactory { _, _ in (.succeed, { _ in [.close] }) }
        #expect(await probeUnit(host: "10.0.0.12", transportFactory: factory) == nil)
        #expect(await factory.allClosed())
    }

    @Test func silenceGivesNilAfterReplyTimeout() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, { _ in [] }) }
        let box = ResultBox { await probeUnit(host: "10.0.0.13", transportFactory: factory, clock: clock) }
        await drive(clock) { box.isDone }
        if case .success(let unit)? = box.value { #expect(unit == nil) } else { Issue.record("no result") }
        let limit = ProbeDefaults.replyTimeout
        #expect(clock.now.offset >= limit && clock.now.offset <= limit + .milliseconds(1500))
        #expect(await factory.allClosed())
    }

    @Test func missingNameFallsBackToHost() async throws {
        let factory = FakeFactory { _, _ in (.succeed, { _ in [.text("{\"cmd\":\"gin\",\"robot\":{\"battery\":5}}\n")] }) }
        let unit = try #require(await probeUnit(host: "10.0.0.14", transportFactory: factory))
        #expect(unit.uuid == nil && unit.name == "10.0.0.14" && unit.id == "10.0.0.14")
    }
}
