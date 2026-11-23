import Foundation
import Testing
import DomeProtocol
@testable import DomeDiscovery

@Suite struct ManualEntryTests {
    @Test(arguments: [
        ("192.168.1.20", "192.168.1.20"),
        ("  192.168.1.20 \n", "192.168.1.20"),
        ("192.168.001.010", "192.168.1.10"),
        ("ws://192.168.1.20:8887/", "192.168.1.20"),
        ("http://10.0.0.5", "10.0.0.5"),
        ("192.168.43.1:8887", "192.168.43.1"),
        ("127.0.0.1", "127.0.0.1"),
        ("Unit-Garage.local", "unit-garage.local"),
        ("unit.local.", "unit.local"),
        ("localhost", "localhost"),
    ])
    func accepted(input: String, expected: String) {
        #expect(ManualEntry.normalizedHost(input) == expected)
    }

    @Test(arguments: [
        "", "   ", "192.168.1.300", "192.168.1", "1.2.3.4.5", "0.1.2.3", "224.0.0.1", "255.255.255.255",
        "192.168.1.20:80", "192.168.1.20/path", "fe80::1", "[::1]", "bad_host", "-bad.local",
        "a..b", "user@host", "1234.1.1.1",
    ])
    func rejected(input: String) {
        #expect(ManualEntry.normalizedHost(input) == nil)
    }
}

@Suite struct IdentityStoreTests {
    @Test func inMemoryRoundTrip() throws {
        let store = InMemoryIdentityStore()
        #expect(store.load() == nil)
        let id = ClientIdentity(uuid: "abc", deviceName: "Phone")
        try store.save(id)
        #expect(store.load() == id)
        let created = try InMemoryIdentityStore().loadOrCreate(deviceName: "Pad")
        #expect(created.deviceName == "Pad" && !created.uuid.isEmpty)
        #expect(try store.loadOrCreate(deviceName: "ignored") == id)
    }

    /// Uses the real keychain under a throwaway service name. Tolerant: when the keychain
    /// is not usable in this environment, the round trip is skipped (and noted), not failed.
    @Test func keychainRoundTripWhenAvailable() throws {
        let store = KeychainIdentityStore(service: "dome-pilot.tests.\(UUID().uuidString)", account: "test")
        #expect(store.load() == nil)
        let id = ClientIdentity(uuid: UUID().uuidString.lowercased(), deviceName: "Test")
        do {
            try store.save(id)
        } catch {
            print("Keychain unavailable in this environment (\(error)); round trip skipped")
            return
        }
        defer { try? store.delete() }
        #expect(store.load() == id)
        let replaced = ClientIdentity(uuid: id.uuid, deviceName: "Renamed")
        try store.save(replaced)                     // second save updates in place
        #expect(store.load() == replaced)
        try store.delete()
        #expect(store.load() == nil)
        try store.delete()                           // deleting nothing is fine
    }
}

@Suite struct DiscoveredUnitTests {
    @Test func idAndCoding() throws {
        let a = unit("u", "N", "10.0.0.1", key: "5")
        #expect(a.id == "u" && a.endpoint == UnitEndpoint(host: "10.0.0.1"))
        #expect(unit(nil, "N", "10.0.0.1").id == "10.0.0.1")
        let data = try JSONEncoder().encode(a)
        #expect(try JSONDecoder().decode(DiscoveredUnit.self, from: data) == a)
    }

    @Test func fromBeacon() {
        let b = Beacon(uuid: "u", name: "N", ip: "10.0.0.9", apMode: true, key: "12")
        let u = DiscoveredUnit(beacon: b, senderHost: "10.0.0.200")
        #expect(u.host == "10.0.0.9" && u.directMode && u.key == "12" && u.source == .beacon)
    }

    @Test func manualSource() async {
        let manual = ManualUnitSource()
        let out = Collector(manual.units())
        manual.add(unit(nil, "typed", "10.0.0.4", source: .manual))
        manual.add(unit(nil, "typed again", "10.0.0.4", source: .manual))
        #expect(await eventually { out.latest?.count == 1 && out.latest?.first?.name == "typed again" })
        manual.remove(id: "10.0.0.4")
        #expect(await eventually { out.latest?.isEmpty == true })
        out.cancel()
    }
}
