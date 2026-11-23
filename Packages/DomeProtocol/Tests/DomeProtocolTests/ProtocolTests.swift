import Foundation
import Testing
@testable import DomeProtocol

@Test func moveCarriesNoSeqAndEndsWithNewline() {
    let text = RobotCommand.move(power: 40, angle: -90).wireText(seq: 7)
    #expect(text == "{\"angle\":-90,\"cmd\":\"move\",\"power\":40}\n")
}

@Test func headDirCarriesNoSeq() {
    #expect(RobotCommand.headDir(5).wireText(seq: 3) == "{\"cmd\":\"head-dir\",\"dir\":1}\n")
}

@Test func modeCarriesSeq() {
    #expect(RobotCommand.mode(15).wireText(seq: 4) == "{\"cmd\":\"mode\",\"mode\":15,\"seq\":4}\n")
}

@Test func powerIsClamped() {
    #expect(RobotCommand.move(power: 250, angle: 0).fields["power"] == .int(100))
}

@Test func unpairNilSendsJSONNull() {
    #expect(RobotCommand.unpair(uuid: nil).wireText(seq: 1) == "{\"cmd\":\"unpair\",\"seq\":1,\"uuid\":null}\n")
}

@Test func parsesGrantSuccessAndFailure() {
    let ok = InboundMessage.parse(frame: "{\"seq\":1,\"resultCode\":0,\"cmd\":\"grantAccess\",\"robot\":{\"name\":\"UNIT-1\",\"battery\":85}}\n")
    guard case .response(let r)? = ok.first else { Issue.record("expected response"); return }
    #expect(r.isOK && r.seq == 1 && r.robot?.battery == 85)

    let bad = InboundMessage.parse(frame: "{\"seq\":1,\"resultCode\":401,\"cmd\":\"grantAccess\"}\n")
    guard case .response(let b)? = bad.first else { Issue.record("expected response"); return }
    #expect(b.isUnauthorized)
}

@Test func parsesSeveralLinesAndSkipsJunk() {
    let frame = "{\"cmd\":\"gin\",\"robot\":{\"battery\":50,\"charging\":1,\"lcd_s\":true}}\nnot json\n{\"cmd\":\"streaming\"}\n"
    let messages = InboundMessage.parse(frame: frame)
    #expect(messages.count == 2)
    guard case .state(let s) = messages[0] else { Issue.record("expected state"); return }
    #expect(s.battery == 50 && s.charging == .charging && s.shortLCD == true)
}

@Test func stateDecodingToleratesWrongTypes() throws {
    let data = Data("{\"battery\":\"lots\",\"name\":\"UNIT-1\",\"error\":\"NO ERROR\"}".utf8)
    let s = try JSONDecoder().decode(RobotState.self, from: data)
    #expect(s.battery == nil && s.name == "UNIT-1" && !s.hasError)
}

@Test func beaconParsing() {
    let d = Data("{\"cmd\":\"updBroadcast\",\"uuid\":\"u\",\"ap_mode\":false,\"name\":\"UNIT-1\",\"ip\":\"10.0.0.5\"}".utf8)
    #expect(Beacon.parse(datagram: d) == Beacon(uuid: "u", name: "UNIT-1", ip: "10.0.0.5", apMode: false))
    #expect(Beacon.parse(datagram: Data("{\"cmd\":\"gin\"}".utf8)) == nil)
}

@Test func driveMath() {
    #expect(DriveMath.move(x: 0, y: 0.05) == nil)
    #expect(DriveMath.move(x: 0, y: 1) == .move(power: 100, angle: 0))
    #expect(DriveMath.move(x: 1, y: 0) == .move(power: 100, angle: 90))
    #expect(DriveMath.move(x: -1, y: 0) == .move(power: 100, angle: -90))
    #expect(DriveMath.move(x: 0, y: -1, speedLimit: 0.5) == .move(power: 50, angle: 180))
    #expect(DriveMath.headDirection(x: -0.8) == -1 && DriveMath.headDirection(x: 0.1) == 0)
}

@Test func ginWinsOverResultCodeAndStreamingRefusalIsRecognised() {
    let m = InboundMessage.parse(frame: "{\"cmd\":\"gin\",\"resultCode\":0,\"robot\":{\"battery\":9}}\n{\"cmd\":\"streaming\",\"resultCode\":421}\n")
    guard case .state(let s) = m[0] else { Issue.record("expected state"); return }
    #expect(s.battery == 9)
    #expect(m[1] == .streamingRefused(resultCode: 421))
}

@Test func replyDecoders() {
    let m = InboundMessage.parse(frame: "{\"cmd\":\"paired_list\",\"seq\":3,\"resultCode\":0,\"clients\":[{\"uuid\":\"a\",\"device_name\":\"Phone\"}]}\n{\"cmd\":\"getWifiList\",\"seq\":4,\"resultCode\":0,\"currentSSID\":\"Home\",\"wifi_list\":[{\"ssid\":\"Home\",\"rssi\":-55}]}")
    guard case .response(let a) = m[0], case .response(let b) = m[1] else { Issue.record("expected responses"); return }
    #expect(a.pairedClients == [PairedClient(uuid: "a", deviceName: "Phone")])
    #expect(b.wifiList == [WifiScanEntry(ssid: "Home", rssi: -55)] && b.currentSSID == "Home" && b.wifiList?.first?.signalLevel == 3)
}

@Test func beaconKeyAndQRPayload() {
    let d = Data("{\"cmd\":\"updBroadcast\",\"uuid\":\"u\",\"ap_mode\":false,\"name\":\"n\",\"ip\":\"10.0.0.5\",\"key\":\"412\"}".utf8)
    #expect(Beacon.parse(datagram: d)?.key == "412")
    #expect(Provisioning.qrPayload(ssid: "Home", password: "secret123", key: "412") == "Home/a/secret123/a/412")
    #expect(!Provisioning.isAcceptablePassword("short") && Provisioning.isAcceptablePassword(""))
}

@Test func driveAndForbiddenClassification() {
    #expect(RobotCommand.move(power: 1, angle: 0).isDriveCommand)
    #expect(RobotCommand.raw(["cmd": .string("head-dir")]).isDriveCommand)
    #expect(RobotCommand.raw(["cmd": .string("reset_mcu")]).isForbidden)
    #expect(!RobotCommand.mode(10).isDriveCommand && RobotCommand.stopAction == .mode(0))
}

@Test func sequenceStepNeverShorterThanTheAction() {
    #expect(SequenceStep(kind: .mode, value: ActionMode.dance.rawValue, seconds: 2).effectiveSeconds == 23)
    #expect(SequenceStep(kind: .sound, value: 0).seconds == 4)
    #expect(SequenceStep(kind: .mode, value: ActionMode.patrol.rawValue).movesUnit)
    #expect(!ActionMode.frontLED.movesUnit)
}

@Test func broadcasterReplaysCurrentThenUpdates() async {
    let b = StateBroadcaster(1)
    var it = b.stream().makeAsyncIterator()
    #expect(await it.next() == 1)
    b.send(2)
    #expect(await it.next() == 2)
    #expect(b.current == 2)
}

@Test func manualClockWakesSleepersInOrderAndHonoursCancellation() async throws {
    let clock = ManualClock()
    let hits = LatestValue(0)
    let looper = Task {
        while true {
            try await clock.sleep(for: .milliseconds(300))
            hits.set(hits.get() + 1)
        }
    }
    await ManualClock.settle()
    await clock.advance(by: .milliseconds(950))
    #expect(hits.get() == 3)
    looper.cancel()
    await ManualClock.settle()
    #expect(clock.sleeperCount == 0)
    await clock.advance(by: .seconds(5))
    #expect(hits.get() == 3)
}

@Test func connectToASilentHostFailsWithinTheTimeout() async {
    // 10.255.255.1 is unroutable on almost any network: packets vanish, nothing answers.
    let t = WebSocketTransport(host: "10.255.255.1", port: 8887, connectTimeout: .seconds(1))
    let start = ContinuousClock.now
    await #expect(throws: (any Error).self) { try await t.connect() }
    #expect(ContinuousClock.now - start < .seconds(4))
}
