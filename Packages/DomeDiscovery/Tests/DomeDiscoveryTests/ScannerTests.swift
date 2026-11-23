import Foundation
import Testing
import DomeProtocol
@testable import DomeDiscovery

// MARK: Beacon listener (real UDP on localhost)

@Suite(.serialized) struct BeaconListenerTests {
    @Test func receivesUnicastBeaconWithKey() async throws {
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: ManualClock())
        let units = Collector(scanner.units())
        let sightings = Collector(scanner.sightings())
        #expect(await eventually { units.values.count >= 1 })
        #expect(units.values.first == [])

        sendDatagram("not json", port: port)
        sendDatagram("{\"cmd\":\"gin\",\"robot\":{}}", port: port)
        sendDatagram(beaconJSON(uuid: "u-1", name: "Unit A", ip: "192.168.1.50", key: "417"), port: port)
        #expect(await eventually { units.latest?.count == 1 })
        let found = try #require(units.latest?.first)
        #expect(found.uuid == "u-1" && found.name == "Unit A" && found.host == "192.168.1.50")
        #expect(found.key == "417" && !found.directMode && found.source == .beacon)
        #expect(await eventually { sightings.values.count == 1 })
        #expect(sightings.values.first?.senderHost == "127.0.0.1")
        #expect(sightings.values.first?.beacon.key == "417")
        #expect(scanner.isAvailable)
        units.cancel()
        sightings.cancel()
    }

    @Test func beaconWithoutUsableIPUsesTheSender() async throws {
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: ManualClock())
        let units = Collector(scanner.units())
        try? await Task.sleep(for: .milliseconds(5))
        sendDatagram(beaconJSON(uuid: "u-2", name: "B", ip: "", apMode: true), port: port)
        #expect(await eventually { units.latest?.count == 1 })
        #expect(units.latest?.first?.host == "127.0.0.1")
        #expect(units.latest?.first?.directMode == true)
        units.cancel()
    }

    @Test func expiresTenSecondsAfterTheLastBeacon() async throws {
        let clock = ManualClock()
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: clock)
        let units = Collector(scanner.units())
        #expect(await eventually { clock.sleeperCount >= 1 })     // the expiry ticker is running
        sendDatagram(beaconJSON(uuid: "u-3", name: "C", ip: "10.1.1.1"), port: port)
        #expect(await eventually { units.latest?.count == 1 })
        await clock.advance(by: .seconds(9))
        #expect(units.latest?.count == 1)
        #expect(await eventually { clock.sleeperCount >= 1 })     // ticker asleep again before time moves on
        await clock.advance(by: .seconds(1))
        #expect(await eventually { units.latest?.isEmpty == true })
        units.cancel()
    }

    @Test func sameUUIDAtNewAddressUpdatesTheHost() async throws {
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: ManualClock())
        let units = Collector(scanner.units())
        try? await Task.sleep(for: .milliseconds(5))
        sendDatagram(beaconJSON(uuid: "u-4", name: "D", ip: "10.1.1.1"), port: port)
        #expect(await eventually { units.latest?.first?.host == "10.1.1.1" })
        sendDatagram(beaconJSON(uuid: "u-4", name: "D", ip: "10.1.1.2"), port: port)
        #expect(await eventually { units.latest?.first?.host == "10.1.1.2" })
        #expect(units.latest?.count == 1)
        units.cancel()
    }

    @Test func repeatedIdenticalBeaconsEmitOnce() async throws {
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: ManualClock())
        let units = Collector(scanner.units())
        let sightings = Collector(scanner.sightings())
        #expect(await eventually { units.values == [[]] })
        for _ in 0..<5 { sendDatagram(beaconJSON(uuid: "u-5", name: "E", ip: "10.1.1.5"), port: port) }
        #expect(await eventually { sightings.values.count == 5 })
        try? await Task.sleep(for: .milliseconds(10))
        #expect(units.values.count == 2)    // [] then the one unit
        units.cancel()
        sightings.cancel()
    }

    @Test func bindFailureIsQuietAndReported() async throws {
        // 192.0.2.1 (TEST-NET-1) is not an address of this machine, so bind fails.
        let scanner = BeaconScanner(port: freeUDPPort(), bindAddress: "192.0.2.1", clock: ManualClock())
        let availability = Collector(scanner.beaconAvailability)
        let units = Collector(scanner.units())
        #expect(await eventually { availability.latest == false })
        #expect(!scanner.isAvailable)
        #expect(await eventually { units.values == [[]] })
        try? await Task.sleep(for: .milliseconds(10))
        #expect(units.values == [[]])       // the stream is alive and empty, not finished
        units.cancel()
        availability.cancel()
    }

    @Test func invalidBindAddressIsQuietAndReported() async {
        let scanner = BeaconScanner(port: 9, bindAddress: "not-an-address", clock: ManualClock())
        let units = Collector(scanner.units())
        #expect(await eventually { !scanner.isAvailable })
        units.cancel()
    }

    @Test func socketIsSharedAndClosedWithTheLastStream() async throws {
        let port = freeUDPPort()
        let scanner = BeaconScanner(port: port, bindAddress: "127.0.0.1", clock: ManualClock())
        let a = Collector(scanner.sightings())
        let b = Collector(scanner.sightings())
        try? await Task.sleep(for: .milliseconds(5))
        sendDatagram(beaconJSON(uuid: "u-6", name: "F", ip: "10.1.1.6"), port: port)
        #expect(await eventually { a.values.count == 1 && b.values.count == 1 })
        a.cancel()
        try? await Task.sleep(for: .milliseconds(5))
        sendDatagram(beaconJSON(uuid: "u-6", name: "F", ip: "10.1.1.6"), port: port)
        #expect(await eventually { b.values.count == 2 })
        b.cancel()
        // After the last stream ends a fresh one opens the socket again and still works.
        try? await Task.sleep(for: .milliseconds(10))
        let c = Collector(scanner.sightings())
        try? await Task.sleep(for: .milliseconds(5))
        sendDatagram(beaconJSON(uuid: "u-6", name: "F", ip: "10.1.1.6"), port: port)
        #expect(await eventually { c.values.count == 1 })
        c.cancel()
    }

    @Test func integerKeyIsReadAsText() {
        let b = Beacon.parse(datagram: Data("{\"cmd\":\"updBroadcast\",\"uuid\":\"u\",\"ap_mode\":false,\"name\":\"N\",\"ip\":\"1.2.3.4\",\"key\":417}".utf8))
        #expect(b?.key == "417")
    }
}

// MARK: Combined scanner (fake sources)

@Suite struct CombinedScannerTests {
    private func beacon(_ uuid: String, _ name: String, _ ip: String, key: String? = nil) -> Beacon {
        Beacon(uuid: uuid, name: name, ip: ip, apMode: false, key: key)
    }

    @Test func deduplicatesByUUIDAndPrefersBeacon() async {
        let beacons = FakeBeaconSource()
        let sweep = FakeScanner()
        let scanner = CombinedScanner(beacons: beacons, sources: [sweep], clock: ManualClock())
        let out = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 })
        sweep.send([unit("A", "Old name", "10.0.0.10"), unit("B", "Bee", "10.0.0.11")])
        #expect(await eventually { out.latest?.count == 2 })
        beacons.send(beacon("A", "New name", "10.0.0.20"))
        #expect(await eventually { out.latest?.first(where: { $0.uuid == "A" })?.source == .beacon })
        let list = out.latest ?? []
        #expect(list.count == 2)
        let a = list.first { $0.uuid == "A" }
        #expect(a?.host == "10.0.0.20" && a?.name == "New name")
        out.cancel()
    }

    @Test func uuidLessEntryAtAKnownHostIsDropped() async {
        let beacons = FakeBeaconSource()
        let manual = FakeScanner()
        let scanner = CombinedScanner(beacons: beacons, sources: [manual], clock: ManualClock())
        let out = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 })
        manual.send([unit(nil, "typed", "10.0.0.20", source: .manual), unit(nil, "typed2", "10.0.0.21", source: .manual)])
        #expect(await eventually { out.latest?.count == 2 })
        beacons.send(beacon("A", "Unit", "10.0.0.20"))
        #expect(await eventually { out.latest?.contains { $0.uuid == "A" } == true })
        #expect(out.latest?.map(\.id).sorted() == ["10.0.0.21", "A"])
        out.cancel()
    }

    @Test func addressChangeFollowsTheUnit() async {
        let beacons = FakeBeaconSource()
        let scanner = CombinedScanner(beacons: beacons, clock: ManualClock())
        let out = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 })
        beacons.send(beacon("A", "Unit", "10.0.0.20"))
        #expect(await eventually { out.latest?.first?.host == "10.0.0.20" })
        beacons.send(beacon("A", "Unit", "10.0.0.30"))
        #expect(await eventually { out.latest?.first?.host == "10.0.0.30" })
        #expect(out.latest?.count == 1)
        out.cancel()
    }

    @Test func beaconEntriesExpireButSweepEntriesFollowTheirSource() async {
        let clock = ManualClock()
        let beacons = FakeBeaconSource()
        let sweep = FakeScanner()
        let scanner = CombinedScanner(beacons: beacons, sources: [sweep], clock: clock)
        let out = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 && clock.sleeperCount >= 1 })
        sweep.send([unit("S", "Swept", "10.0.0.50")])
        beacons.send(beacon("A", "Heard", "10.0.0.20"))
        #expect(await eventually { out.latest?.count == 2 })
        await clock.advance(by: .seconds(6))
        beacons.send(beacon("A", "Heard", "10.0.0.20"))      // heard again at t = 6 s
        try? await Task.sleep(for: .milliseconds(5))
        #expect(await eventually { clock.sleeperCount >= 1 })
        await clock.advance(by: .seconds(9))                  // t = 15 s: 9 s since the last beacon
        #expect(out.latest?.count == 2)
        #expect(await eventually { clock.sleeperCount >= 1 })
        await clock.advance(by: .seconds(1))                  // t = 16 s: 10 s
        #expect(await eventually { out.latest?.map(\.id) == ["S"] })
        await clock.advance(by: .seconds(60))
        #expect(out.latest?.map(\.id) == ["S"])               // sweep entries do not expire by time
        sweep.send([])
        #expect(await eventually { out.latest?.isEmpty == true })
        out.cancel()
    }

    @Test func emitsOnlyOnChange() async {
        let beacons = FakeBeaconSource()
        let sweep = FakeScanner()
        let scanner = CombinedScanner(beacons: beacons, sources: [sweep], clock: ManualClock())
        let out = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 })
        beacons.send(beacon("A", "Unit", "10.0.0.20"))
        #expect(await eventually { out.latest?.count == 1 })
        let emitted = out.values.count
        for _ in 0..<5 { beacons.send(beacon("A", "Unit", "10.0.0.20")) }
        sweep.send([unit("A", "Unit", "10.0.0.20")])          // same uuid: hidden behind the beacon entry
        try? await Task.sleep(for: .milliseconds(20))
        #expect(out.values.count == emitted)
        beacons.send(beacon("A", "Renamed", "10.0.0.20"))
        #expect(await eventually { out.values.count == emitted + 1 })
        #expect(out.latest?.first?.name == "Renamed")
        out.cancel()
    }

    @Test func demoBeaconsCanFeedTheScanner() async {
        let (stream, continuation) = AsyncStream<Beacon>.makeStream()
        let source = BeaconStreamSource { stream }
        let scanner = CombinedScanner(beacons: source, clock: ManualClock())
        let out = Collector(scanner.units())
        continuation.yield(Beacon(uuid: "demo-1", name: "Demo unit", ip: "demo.local", apMode: false))
        #expect(await eventually { out.latest?.first?.source == .demo })
        #expect(out.latest?.first?.host == "demo.local")
        out.cancel()
    }

    @Test func droppingTheStreamStopsTheSources() async {
        let beacons = FakeBeaconSource()
        let scanner = CombinedScanner(beacons: beacons, clock: ManualClock())
        var out: Collector<[DiscoveredUnit]>? = Collector(scanner.units())
        #expect(await eventually { beacons.subscriberCount == 1 })
        out?.cancel()
        out = nil
        #expect(await eventually { beacons.subscriberCount == 0 })
    }

    @Test func mergerRules() {
        var m = UnitMerger(beaconExpiry: .seconds(10))
        m.replace(source: 0, with: [unit("A", "", "10.0.0.1"), unit(nil, "x", "10.0.0.1")], at: .zero)
        m.replace(source: 1, with: [unit("A", "Named", "10.0.0.2", source: .manual)], at: .seconds(1))
        let list = m.merged()
        // The sweep entry wins over manual, takes the name it lacked, and the uuid-less
        // entry at the same host is dropped.
        #expect(list.count == 1)
        #expect(list[0].host == "10.0.0.1" && list[0].name == "Named" && list[0].source == .sweep)
    }
}

// MARK: Subnet sweeper (fake transports)

@Suite struct SubnetSweeperTests {
    private func respondingFactory(units: [String: String], clock: ManualClock) -> FakeFactory {
        FakeFactory(now: { clock.now.offset }) { host, _ in
            if let uuid = units[host] {
                return (.succeed, { _ in [.text(ginFrame(uuid: uuid, name: "Unit \(uuid)"))] })
            }
            return (.fail, { _ in [] })
        }
    }

    @Test func probesEachHostOnceAndSkipsExcluded() async {
        let clock = ManualClock()
        let factory = respondingFactory(units: ["10.0.0.3": "C"], clock: clock)
        let sweeper = SubnetSweeper(transportFactory: factory, exclude: { ["10.0.0.2"] }, clock: clock,
                                    pauseBetweenPasses: .seconds(15),
                                    hosts: { ["10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.1", "10.0.0.3", "10.0.0.4"] })
        let out = Collector(sweeper.units())
        #expect(await eventually { out.latest?.count == 1 && factory.count == 3 })
        try? await Task.sleep(for: .milliseconds(10))
        #expect(factory.hosts.sorted() == ["10.0.0.1", "10.0.0.3", "10.0.0.4"])
        #expect(factory.all.allSatisfy { $0.port == 8887 })
        #expect(out.latest?.first?.uuid == "C" && out.latest?.first?.source == .sweep)
        // Nothing more until the pause is over, then exactly one more pass.
        #expect(await eventually { clock.sleeperCount == 1 && factory.closed == 3 })   // pass over, pausing
        await clock.advance(by: .seconds(14))
        #expect(factory.count == 3)
        await clock.advance(by: .seconds(1))
        #expect(await eventually { factory.count == 6 })
        try? await Task.sleep(for: .milliseconds(10))
        #expect(factory.count == 6)
        #expect(!factory.hosts.contains("10.0.0.2"))
        #expect(await factory.allClosed())
        out.cancel()
    }

    @Test func respectsTheConcurrencyCap() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.hang, { _ in [] }) }
        let hosts = (1...40).map { "10.0.1.\($0)" }
        let sweeper = SubnetSweeper(transportFactory: factory, clock: clock, hosts: { hosts })
        let out = Collector(sweeper.units())
        #expect(await eventually { factory.count == 16 })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(factory.count == 16)                   // the rest wait for a free slot
        await drive(clock, step: .milliseconds(250), maxTotal: .seconds(10)) { factory.count == 40 && factory.closed == 40 }
        #expect(factory.count == 40)
        #expect(factory.maxConcurrent == 16)
        #expect(Set(factory.hosts).count == 40)        // no host twice in the pass
        #expect(await factory.allClosed())
        out.cancel()
    }

    @Test func unitsLeaveAfterAPassThatMissesThem() async {
        let clock = ManualClock()
        let present = Locked<Set<String>>(["10.0.0.5", "10.0.0.6"])
        let factory = FakeFactory { host, _ in
            present.get().contains(host)
                ? (.succeed, { _ in [.text(ginFrame(uuid: "id-\(host)", name: host))] })
                : (.fail, { _ in [] })
        }
        let sweeper = SubnetSweeper(transportFactory: factory, clock: clock, pauseBetweenPasses: .seconds(15),
                                    hosts: { ["10.0.0.5", "10.0.0.6", "10.0.0.7"] })
        let out = Collector(sweeper.units())
        #expect(await eventually { out.latest?.count == 2 && factory.closed == 3 && clock.sleeperCount == 1 })
        present.set(["10.0.0.5"])
        await clock.advance(by: .seconds(15))
        #expect(await eventually { out.latest?.map(\.host) == ["10.0.0.5"] })
        out.cancel()
    }

    @Test func unitAtAnExcludedHostIsKept() async {
        let clock = ManualClock()
        let excluded = Locked<Set<String>>([])
        let factory = respondingFactory(units: ["10.0.0.5": "E"], clock: clock)
        let sweeper = SubnetSweeper(transportFactory: factory, exclude: { excluded.get() }, clock: clock,
                                    pauseBetweenPasses: .seconds(15), hosts: { ["10.0.0.5"] })
        let out = Collector(sweeper.units())
        #expect(await eventually { out.latest?.count == 1 && clock.sleeperCount == 1 })
        excluded.set(["10.0.0.5"])                      // the app now has a live session there
        await clock.advance(by: .seconds(15))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(factory.count == 1)                    // not probed again
        #expect(out.latest?.map(\.uuid) == ["E"])      // still listed
        out.cancel()
    }

    @Test func noNetworkMeansNoProbes() async {
        let clock = ManualClock()
        let factory = FakeFactory { _, _ in (.succeed, { _ in [] }) }
        let sweeper = SubnetSweeper(transportFactory: factory, clock: clock, hosts: { [] })
        let out = Collector(sweeper.units())
        #expect(await eventually { clock.sleeperCount == 1 })
        #expect(factory.count == 0 && out.values == [[]])
        out.cancel()
    }
}

// MARK: Subnet arithmetic

@Suite struct LocalNetworkTests {
    @Test func slash24() throws {
        let iface = try #require(IPv4Interface(name: "en0", address: "192.168.1.37", netmask: "255.255.255.0"))
        let hosts = LocalNetwork.sweepHosts(for: iface)
        #expect(hosts.count == 253)
        #expect(hosts.first == "192.168.1.1" && hosts.last == "192.168.1.254")
        #expect(!hosts.contains("192.168.1.37") && !hosts.contains("192.168.1.0") && !hosts.contains("192.168.1.255"))
    }

    @Test func largerNetworksAreCappedToTheOwnSlash24() throws {
        let iface = try #require(IPv4Interface(name: "en0", address: "10.20.30.40", netmask: "255.255.0.0"))
        let hosts = LocalNetwork.sweepHosts(for: iface)
        #expect(hosts.count == 253)
        #expect(hosts.allSatisfy { $0.hasPrefix("10.20.30.") })
    }

    @Test func smallerNetworksStaySmall() throws {
        let iface = try #require(IPv4Interface(name: "en0", address: "172.16.5.66", netmask: "255.255.255.240"))
        #expect(LocalNetwork.sweepHosts(for: iface) == (65...78).filter { $0 != 66 }.map { "172.16.5.\($0)" })
        let p2p = try #require(IPv4Interface(name: "en0", address: "172.16.5.66", netmask: "255.255.255.254"))
        #expect(LocalNetwork.sweepHosts(for: p2p).isEmpty)
    }

    @Test func prefersWiFiAndSkipsCellularVPNAndLinkLocal() throws {
        let list = [
            IPv4Interface(name: "pdp_ip0", address: "10.1.1.1", netmask: "255.255.255.0"),
            IPv4Interface(name: "utun3", address: "10.8.0.2", netmask: "255.255.255.0"),
            IPv4Interface(name: "en2", address: "169.254.3.3", netmask: "255.255.0.0"),
            IPv4Interface(name: "en5", address: "192.168.2.9", netmask: "255.255.255.0"),
            IPv4Interface(name: "en0", address: "192.168.1.9", netmask: "255.255.255.0"),
        ].compactMap { $0 }
        #expect(LocalNetwork.preferredInterface(from: list)?.name == "en0")
        #expect(LocalNetwork.preferredInterface(from: Array(list.prefix(4)))?.name == "en5")
        #expect(LocalNetwork.preferredInterface(from: Array(list.prefix(3))) == nil)
    }

    @Test func realInterfacesDoNotCrash() {
        _ = LocalNetwork.interfaces()
        #expect(LocalNetwork.currentSweepHosts().count <= 254)
    }
}
