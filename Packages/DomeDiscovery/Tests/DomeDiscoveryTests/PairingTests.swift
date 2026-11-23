import Foundation
import Testing
import DomeProtocol
@testable import DomeDiscovery

private let me = ClientIdentity(uuid: "client-uuid-1", deviceName: "Test Phone")

/// Responds to grantAccess with `grantCode`, and to the follow-up command per `follow`.
private func responder(grantCode: Int, grantSeq: Int? = 1,
                       follow: @escaping @Sendable ([String: JSONValue]) -> [FakeReply] = { _ in [] })
    -> @Sendable (String) -> [FakeReply] {
    { text in
        let obj = sentObject(text)
        if obj["cmd"] == .string("grantAccess") {
            let robot = grantCode == 0 ? "\"robot\":{\"battery\":77,\"name\":\"Unit\"}" : ""
            var replies: [FakeReply] = [.text(ginFrame(uuid: "x", name: "noise"))]
            replies.append(.text(reply("grantAccess", seq: grantSeq, code: grantCode, extra: robot)))
            if grantCode == 401 { replies.append(.close) }
            return replies
        }
        return follow(obj)
    }
}

private func coordinator(_ factory: FakeFactory, clock: ManualClock = ManualClock(),
                         hotspot: (any HotspotJoining)? = nil,
                         scanner: any UnitScanner = FakeScanner(),
                         exclude: @escaping @Sendable () -> Set<String> = { [] }) -> PairingCoordinator {
    PairingCoordinator(identity: me, transportFactory: factory, hotspot: hotspot, scanner: scanner, clock: clock,
                       exclude: exclude)
}

private func pairingError(_ error: Error?) -> PairingError? { error as? PairingError }

/// The gaps between successive times are at least `gaps` (the code sleeps on the clock) and
/// not much more (the test advances the clock in small steps, so it can overshoot a little).
private func spacedBy(_ times: [Duration], _ gaps: [Duration]) -> Bool {
    guard times.count == gaps.count + 1 else { return false }
    return zip(zip(times, times.dropFirst()), gaps).allSatisfy { pair, gap in
        let (a, b) = pair
        return b - a >= gap && b - a <= gap + .seconds(1)
    }
}

@Suite struct RegisterTests {
    @Test func successReturnsStateAndCloses() async throws {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let state = try await coordinator(factory).register(host: "192.168.43.1")
        #expect(state.battery == 77)
        #expect(factory.count == 1 && factory.all[0].port == 8887)
        let sent = await factory.all[0].transport.sent
        #expect(sent == [RobotCommand.grantAccess(uuid: me.uuid, deviceName: me.deviceName).wireText(seq: 1)])
        #expect(await factory.allClosed())
    }

    @Test func registerOtherSendsTheirIdentity() async throws {
        let other = ClientIdentity(uuid: "hub-uuid", deviceName: "Hub")
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        try await coordinator(factory).register(other, host: "10.0.0.2")
        let sent = sentObject(await factory.all[0].transport.sent[0])
        #expect(sent["uuid"] == .string("hub-uuid") && sent["device_name"] == .string("Hub") && sent["seq"] == .int(1))
        #expect(await factory.allClosed())
    }

    @Test(arguments: [401, 411])
    func notAcceptingNewClients(code: Int) async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: code)) }
        await #expect(throws: PairingError.notAcceptingNewClients(resultCode: code)) {
            _ = try await coordinator(factory).register(host: "10.0.0.2")
        }
        #expect(factory.count == 1)          // a rejection is not retried
        #expect(await factory.allClosed())
    }

    @Test(arguments: [301, 412, 500])
    func otherCodesAreRejected(code: Int) async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: code)) }
        await #expect(throws: PairingError.rejected(resultCode: code)) {
            _ = try await coordinator(factory).register(host: "10.0.0.2")
        }
        #expect(factory.count == 1)
        #expect(await factory.allClosed())
    }

    @Test func replyWithOtherSeqIsIgnored() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0, grantSeq: 9)) }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.register(host: "10.0.0.2") }
        await drive(clock) { box.isDone }
        #expect(pairingError(box.error) == .timedOut)
    }

    @Test func replyWithoutSeqIsAccepted() async throws {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0, grantSeq: nil)) }
        let state = try await coordinator(factory).register(host: "10.0.0.2")
        #expect(state.battery == 77)
    }

    @Test func silenceTimesOutAfterTenSeconds() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, { _ in [] }) }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.register(host: "10.0.0.2") }
        // Connected, grantAccess sent, and only the reply timer is sleeping.
        #expect(await eventually {
            guard let t = factory.all.first?.transport else { return false }
            return await t.sent.count == 1 && clock.sleeperCount == 1
        })
        await clock.advance(by: .milliseconds(9_900))
        try? await Task.sleep(for: .milliseconds(5))
        #expect(!box.isDone)
        await drive(clock) { box.isDone }
        #expect(pairingError(box.error) == .timedOut)
        #expect(clock.now.offset <= .seconds(12))
        #expect(await factory.allClosed())
    }

    @Test func socketClosedBeforeReplyIsTimedOut() async {
        let factory = FakeFactory { _, _ in (.succeed, { _ in [.close] }) }
        await #expect(throws: PairingError.timedOut) {
            _ = try await coordinator(factory).register(host: "10.0.0.2")
        }
        #expect(factory.count == 1)
        #expect(await factory.allClosed())
    }

    @Test func failedConnectsAreRetriedWithBackoffFiveThenTenSeconds() async throws {
        let clock = ManualClock()
        let factory = FakeFactory(now: { clock.now.offset }) { _, attempt in
            (attempt < 2 ? .fail : .succeed, responder(grantCode: 0))
        }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.register(host: "10.0.0.2") }
        await drive(clock, step: .milliseconds(250)) { box.isDone }
        if case .success(let state)? = box.value { #expect(state.battery == 77) } else { Issue.record("\(String(describing: box.value))") }
        #expect(factory.count == 3)
        #expect(spacedBy(factory.all.map(\.at), [.seconds(5), .seconds(10)]))
        #expect(await factory.allClosed())
    }

    @Test func givesUpAfterThreeRetries() async {
        let clock = ManualClock()
        let factory = FakeFactory(now: { clock.now.offset }) { _, _ in (.fail, { _ in [] }) }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.register(host: "10.0.0.2") }
        await drive(clock, step: .milliseconds(250)) { box.isDone }
        #expect(pairingError(box.error) == .unitNotFound)
        #expect(factory.count == 4)
        #expect(spacedBy(factory.all.map(\.at), [.seconds(5), .seconds(10), .seconds(10)]))
        #expect(await factory.allClosed())
    }

    @Test func hangingConnectTimesOutAndIsRetried() async throws {
        let clock = ManualClock()
        let factory = FakeFactory(now: { clock.now.offset }) { _, attempt in
            (attempt == 0 ? .hang : .succeed, responder(grantCode: 0))
        }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.register(host: "10.0.0.2") }
        await drive(clock, step: .milliseconds(250)) { box.isDone }
        #expect(box.error == nil)
        #expect(factory.count == 2)
        #expect(spacedBy(factory.all.map(\.at), [.seconds(10)]))   // 5 s connect timeout + 5 s spacing
        #expect(await factory.allClosed())
    }
}

@Suite struct SessionActiveTests {
    private static let live: @Sendable () -> Set<String> = { ["10.0.0.9"] }

    @Test func registerRefusesAHostWithALiveSessionWithoutConnecting() async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let c = coordinator(factory, exclude: Self.live)
        await #expect(throws: PairingError.sessionActive) { _ = try await c.register(host: "10.0.0.9") }
        await #expect(throws: PairingError.sessionActive) {
            try await c.register(ClientIdentity(uuid: "hub", deviceName: "Hub"), host: "10.0.0.9")
        }
        #expect(factory.count == 0)
    }

    @Test func wifiExchangesRefuseAHostWithALiveSessionWithoutConnecting() async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let c = coordinator(factory, exclude: Self.live)
        await #expect(throws: PairingError.sessionActive) { _ = try await c.wifiNetworks(host: "10.0.0.9") }
        await #expect(throws: PairingError.sessionActive) {
            try await c.sendWifiCredentials(host: "10.0.0.9", ssid: "Home", password: "password1")
        }
        #expect(factory.count == 0)
    }

    @Test func otherHostsAreUnaffected() async throws {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let state = try await coordinator(factory, exclude: Self.live).register(host: "10.0.0.2")
        #expect(state.battery == 77)
        #expect(factory.count == 1)
    }

    @Test func excludeIsCheckedAtCallTime() async throws {
        let live = LockedSet(["10.0.0.9"])
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let c = coordinator(factory, exclude: { live.value })
        await #expect(throws: PairingError.sessionActive) { _ = try await c.register(host: "10.0.0.9") }
        live.set([])
        _ = try await c.register(host: "10.0.0.9")
        #expect(factory.count == 1)
    }
}

private final class LockedSet: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Set<String>
    init(_ v: Set<String>) { _value = v }
    var value: Set<String> { lock.withLock { _value } }
    func set(_ v: Set<String>) { lock.withLock { _value = v } }
}

@Suite struct WifiFallbackTests {
    @Test func wifiNetworksAuthenticatesThenListsOnTheSameSocket() async throws {
        let factory = FakeFactory { _, _ in
            (.succeed, responder(grantCode: 0) { obj in
                obj["cmd"] == .string("getWifiList")
                    ? [.text(reply("getWifiList", seq: obj["seq"]?.intValue, code: 0,
                                   extra: "\"currentSSID\":\"\",\"wifi_list\":[{\"ssid\":\"Home\",\"rssi\":-48},{\"ssid\":\"Next door\",\"rssi\":-80}]"))]
                    : []
            })
        }
        let list = try await coordinator(factory).wifiNetworks(host: "192.168.43.1")
        #expect(list == [WifiScanEntry(ssid: "Home", rssi: -48), WifiScanEntry(ssid: "Next door", rssi: -80)])
        #expect(factory.count == 1)
        let sent = await factory.all[0].transport.sent.map(sentObject)
        #expect(sent.map { $0["cmd"] } == [.string("grantAccess"), .string("getWifiList")])
        #expect(sent.map { $0["seq"] } == [.int(1), .int(2)])
        #expect(await factory.allClosed())
    }

    @Test func wifiNetworksStopsAtAuthFailure() async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 411)) }
        await #expect(throws: PairingError.notAcceptingNewClients(resultCode: 411)) {
            _ = try await coordinator(factory).wifiNetworks(host: "10.0.0.3")
        }
        #expect(await factory.all[0].transport.sent.count == 1)
        #expect(await factory.allClosed())
    }

    @Test func wifiNetworksNonZeroCodeIsRejected() async {
        let factory = FakeFactory { _, _ in
            (.succeed, responder(grantCode: 0) { obj in [.text(reply("getWifiList", seq: 2, code: 410))] })
        }
        await #expect(throws: PairingError.rejected(resultCode: 410)) {
            _ = try await coordinator(factory).wifiNetworks(host: "10.0.0.3")
        }
        #expect(await factory.allClosed())
    }

    @Test func wifiNetworksTimesOut() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.wifiNetworks(host: "10.0.0.3") }
        await drive(clock) { box.isDone }
        #expect(pairingError(box.error) == .timedOut)
        #expect(clock.now.offset >= .seconds(10) && clock.now.offset <= .seconds(12))
        #expect(await factory.allClosed())
    }

    @Test func sendWifiCredentialsSuccess() async throws {
        let factory = FakeFactory { _, _ in
            (.succeed, responder(grantCode: 0) { obj in
                obj["cmd"] == .string("connectWifi") ? [.text(reply("connectWifi", seq: 2, code: 0))] : []
            })
        }
        try await coordinator(factory).sendWifiCredentials(host: "192.168.43.1", ssid: "Home", password: "password1")
        let sent = await factory.all[0].transport.sent.map(sentObject)
        #expect(sent.count == 2)
        #expect(sent[1]["ssid"] == .string("Home") && sent[1]["wifi_pw"] == .string("password1") && sent[1]["seq"] == .int(2))
        #expect(await factory.allClosed())
    }

    @Test(arguments: [412, 414, 410])
    func sendWifiCredentialsRejected(code: Int) async {
        let factory = FakeFactory { _, _ in
            (.succeed, responder(grantCode: 0) { _ in [.text(reply("connectWifi", seq: 2, code: code))] })
        }
        await #expect(throws: PairingError.wifiRejected(resultCode: code)) {
            try await coordinator(factory).sendWifiCredentials(host: "10.0.0.3", ssid: "Home", password: "")
        }
        #expect(await factory.allClosed())
    }

    @Test func sendWifiCredentialsAuthFailure() async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 401)) }
        await #expect(throws: PairingError.notAcceptingNewClients(resultCode: 401)) {
            try await coordinator(factory).sendWifiCredentials(host: "10.0.0.3", ssid: "Home", password: "password1")
        }
        #expect(await factory.allClosed())
    }

    @Test func shortPasswordIsRefusedWithoutConnecting() async {
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        await #expect(throws: PairingError.wifiRejected(resultCode: 412)) {
            try await coordinator(factory).sendWifiCredentials(host: "10.0.0.3", ssid: "Home", password: "short")
        }
        #expect(factory.count == 0)
    }

    @Test func sendWifiCredentialsWaitsThirtySeconds() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, responder(grantCode: 0)) }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.sendWifiCredentials(host: "10.0.0.3", ssid: "Home", password: "password1") }
        await drive(clock) { box.isDone }
        #expect(pairingError(box.error) == .timedOut)
        #expect(clock.now.offset >= .seconds(30) && clock.now.offset <= .seconds(32))
        #expect(await factory.allClosed())
    }

    @Test func connectFailureIsRetriedForWifiToo() async throws {
        let clock = ManualClock()
        let factory = FakeFactory(now: { clock.now.offset }) { _, attempt in
            (attempt == 0 ? .fail : .succeed, responder(grantCode: 0) { _ in
                [.text(reply("getWifiList", seq: 2, code: 0, extra: "\"wifi_list\":[]"))]
            })
        }
        let c = coordinator(factory, clock: clock)
        let box = ResultBox { try await c.wifiNetworks(host: "10.0.0.3") }
        await drive(clock, step: .milliseconds(250)) { box.isDone }
        if case .success(let list)? = box.value { #expect(list.isEmpty) } else { Issue.record("expected success") }
        #expect(factory.count == 2)
        #expect(await factory.allClosed())
    }
}

/// Records join attempts; fails for the prefixes in `failing`.
private final class FakeHotspot: HotspotJoining, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts: [(String, String)] = []
    private let failing: Set<String>

    init(failing: Set<String>) { self.failing = failing }

    func join(ssidPrefix: String, passphrase: String) async throws {
        lock.withLock { attempts.append((ssidPrefix, passphrase)) }
        if failing.contains(ssidPrefix) { throw FakeError() }
    }

    func leaveJoinedHotspot() async {}

    var tried: [String] { lock.lock(); defer { lock.unlock() }; return attempts.map(\.0) }
    var passphrases: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(attempts.map(\.1)) }
}

@Suite struct HotspotTests {
    let factory = FakeFactory { _, _ in (.fail, { _ in [] }) }

    @Test func noJoinerIsUnavailable() async {
        await #expect(throws: PairingError.hotspotUnavailable) {
            try await coordinator(factory, hotspot: nil).joinDirectModeHotspot()
        }
    }

    @Test func firstPrefixWorks() async throws {
        let hotspot = FakeHotspot(failing: [])
        try await coordinator(factory, hotspot: hotspot).joinDirectModeHotspot()
        #expect(hotspot.tried == [ProtocolConstants.directModeSSIDPrefixes[0]])
        #expect(hotspot.passphrases == [ProtocolConstants.directModePassphrase])
    }

    @Test func fallsBackToTheSecondPrefix() async throws {
        let hotspot = FakeHotspot(failing: [ProtocolConstants.directModeSSIDPrefixes[0]])
        try await coordinator(factory, hotspot: hotspot).joinDirectModeHotspot()
        #expect(hotspot.tried == ProtocolConstants.directModeSSIDPrefixes)
    }

    @Test func allPrefixesFailing() async {
        let hotspot = FakeHotspot(failing: Set(ProtocolConstants.directModeSSIDPrefixes))
        await #expect(throws: PairingError.hotspotUnavailable) {
            try await coordinator(factory, hotspot: hotspot).joinDirectModeHotspot()
        }
        #expect(hotspot.tried == ProtocolConstants.directModeSSIDPrefixes)
    }
}

@Suite struct ProvisioningTests {
    let factory = FakeFactory { _, _ in (.fail, { _ in [] }) }

    @Test func keyAndPayload() {
        let c = coordinator(factory)
        for _ in 0..<200 {
            let key = c.makeProvisioningKey()
            let n = Int(key)
            #expect(n.map { (0...998).contains($0) } == true)
            #expect(n.map(String.init) == key)
        }
        #expect(c.qrPayload(ssid: "Home", password: "password1", key: "42") == "Home/a/password1/a/42")
    }

    @Test func waitForProvisionedUnitMatchesKeyInLocalModeOnly() async throws {
        let clock = ManualClock()
        let scanner = FakeScanner()
        let c = coordinator(factory, clock: clock, scanner: scanner)
        let box = ResultBox { try await c.waitForProvisionedUnit(key: "417", timeout: .seconds(60)) }
        scanner.send([unit("a", "A", "10.0.0.5", source: .beacon, directMode: true, key: "417"),
                      unit("b", "B", "10.0.0.6", source: .beacon, key: "418"),
                      unit("c", "C", "10.0.0.7", source: .beacon)])
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!box.isDone)
        scanner.send([unit("a", "A", "10.0.0.9", source: .beacon, key: "417")])
        #expect(await eventually { box.isDone })
        if case .success(let u)? = box.value {
            #expect(u.uuid == "a" && u.host == "10.0.0.9" && !u.directMode)
        } else { Issue.record("expected success, got \(String(describing: box.value))") }
    }

    @Test func waitForProvisionedUnitTimesOut() async {
        let clock = ManualClock()
        let scanner = FakeScanner()
        let c = coordinator(factory, clock: clock, scanner: scanner)
        let box = ResultBox { try await c.waitForProvisionedUnit(key: "1", timeout: .seconds(90)) }
        await drive(clock, step: .seconds(5)) { box.isDone }
        #expect(pairingError(box.error) == .timedOut)
        #expect(clock.now.offset >= .seconds(90) && clock.now.offset <= .seconds(95))
    }

    @Test func waitForUnitMatchesUUID() async throws {
        let scanner = FakeScanner()
        scanner.send([unit("other", "O", "10.0.0.2", source: .beacon),
                      unit("mine", "M", "192.168.43.1", source: .beacon, directMode: true)])
        let c = coordinator(factory, scanner: scanner)
        let box = ResultBox { try await c.waitForUnit(uuid: "mine", timeout: .seconds(60)) }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!box.isDone)
        scanner.send([unit("mine", "M", "10.0.0.40", source: .sweep)])
        #expect(await eventually { box.isDone })
        if case .success(let u)? = box.value { #expect(u.host == "10.0.0.40") } else { Issue.record("expected success") }
    }

    @Test func waitForUnitTimesOut() async {
        let clock = ManualClock()
        let c = coordinator(factory, clock: clock, scanner: FakeScanner())
        let box = ResultBox { try await c.waitForUnit(uuid: "x", timeout: .seconds(30)) }
        await drive(clock, step: .seconds(1)) { box.isDone }
        #expect(pairingError(box.error) == .unitDidNotRejoin)
    }
}
