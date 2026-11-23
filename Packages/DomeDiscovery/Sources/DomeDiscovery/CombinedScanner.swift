import Foundation
import DomeProtocol

/// Merges beacon sightings and other scanners into one list.
///
/// - De-duplicates by uuid, falling back to host for units whose uuid is unknown (a
///   uuid-less entry at the same host as a known unit is dropped).
/// - Prefers beacon data over sweep data, then sweep over manual over demo; among
///   equals, the most recent sighting wins. So when a known uuid appears at a new
///   address, the entry's `host` follows it.
/// - Beacon sightings expire `beaconExpiry` (10 s) after the last one. Lists from the
///   other sources are taken as they are: each source removes its own stale entries
///   (`SubnetSweeper` drops a unit after one full pass that did not find it).
/// - Emits only when the list changes (`lastSeen` alone is not a change). Sorted by name, then id.
public struct CombinedScanner: UnitScanner {
    private let beaconSource: (any BeaconSource)?
    private let sources: [any UnitScanner]
    private let clock: any Clock<Duration>
    private let beaconExpiry: Duration
    private let beaconHosts: Locked<Set<String>>?

    public init(beacons: (any BeaconSource)?, sources: [any UnitScanner] = [],
                clock: any Clock<Duration> = ContinuousClock(),
                beaconExpiry: Duration = .seconds(10)) {
        self.beaconSource = beacons
        self.sources = sources
        self.clock = clock
        self.beaconExpiry = beaconExpiry
        self.beaconHosts = nil
    }

    /// The standard setup: a `BeaconScanner` on `beaconPort` plus a `SubnetSweeper`.
    /// The sweeper skips hosts in `exclude()` and hosts currently heard by beacon (no point
    /// spending one of the unit's rate-limited connections on a unit we already see).
    public init(transportFactory: any TransportFactory,
                exclude: @escaping @Sendable () -> Set<String> = { [] },
                beaconPort: Int = ProtocolConstants.beaconPort,
                clock: any Clock<Duration> = ContinuousClock()) {
        let known = Locked<Set<String>>([])
        let sweeper = SubnetSweeper(transportFactory: transportFactory,
                                    exclude: { exclude().union(known.get()) },
                                    clock: clock)
        self.beaconSource = BeaconScanner(port: beaconPort, clock: clock)
        self.sources = [sweeper]
        self.clock = clock
        self.beaconExpiry = .seconds(10)
        self.beaconHosts = known
    }

    /// Availability of the beacon source; false when this scanner has none.
    public var beaconAvailability: AsyncStream<Bool> {
        beaconSource?.availability() ?? AsyncStream { $0.yield(false) }
    }

    public func units() -> AsyncStream<[DiscoveredUnit]> {
        let time = TimeSource(clock)
        let beaconSource = self.beaconSource
        let sources = self.sources
        let expiry = beaconExpiry
        let beaconHosts = self.beaconHosts
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let state = MergeState(expiry: expiry, time: time, beaconHosts: beaconHosts) { list in
                continuation.yield(list)
            }
            continuation.yield([])
            var tasks: [Task<Void, Never>] = []
            if let beaconSource {
                let stream = beaconSource.sightings()
                tasks.append(Task {
                    for await sighting in stream { state.observe(sighting) }
                })
                tasks.append(Task {
                    while true {
                        do { try await time.sleep(.seconds(1)) } catch { return }
                        state.prune()
                    }
                })
            }
            for (index, source) in sources.enumerated() {
                let stream = source.units()
                tasks.append(Task {
                    for await list in stream { state.replace(source: index, with: list) }
                })
            }
            let running = tasks
            continuation.onTermination = { _ in
                for task in running { task.cancel() }
            }
        }
    }
}

/// Thread-safe holder of a `UnitMerger` that publishes changes.
final class MergeState: @unchecked Sendable {
    private let lock = NSLock()
    private var merger: UnitMerger
    private let time: TimeSource
    private let beaconHosts: Locked<Set<String>>?
    private let publish: @Sendable ([DiscoveredUnit]) -> Void

    init(expiry: Duration, time: TimeSource, beaconHosts: Locked<Set<String>>?,
         publish: @escaping @Sendable ([DiscoveredUnit]) -> Void) {
        self.merger = UnitMerger(beaconExpiry: expiry)
        self.time = time
        self.beaconHosts = beaconHosts
        self.publish = publish
    }

    func observe(_ sighting: BeaconSighting) {
        let now = time.elapsed()
        apply { $0.observe(sighting, at: now, date: Date()) }
    }

    func replace(source: Int, with list: [DiscoveredUnit]) {
        let now = time.elapsed()
        apply { $0.replace(source: source, with: list, at: now) }
    }

    func prune() {
        let now = time.elapsed()
        apply { $0.prune(now: now) }
    }

    private func apply(_ change: (inout UnitMerger) -> Void) {
        lock.lock()
        change(&merger)
        let hosts = merger.beaconHosts
        let changed = merger.takeIfChanged()
        // Publish under the lock so lists reach the stream in the order they were made.
        beaconHosts?.set(hosts)
        if let changed { publish(changed) }
        lock.unlock()
    }
}

/// The merge rules, free of threads and clocks so they can be tested directly.
struct UnitMerger {
    private struct Entry {
        var unit: DiscoveredUnit
        var at: Duration
    }

    let beaconExpiry: Duration
    private var sightings: [String: Entry] = [:]
    private var lists: [Int: [Entry]] = [:]
    private var lastEmitted: [DiscoveredUnit] = []

    init(beaconExpiry: Duration) {
        self.beaconExpiry = beaconExpiry
    }

    var beaconHosts: Set<String> { Set(sightings.values.map(\.unit.host)) }

    mutating func observe(_ sighting: BeaconSighting, at now: Duration, date: Date) {
        let unit = DiscoveredUnit(beacon: sighting.beacon, senderHost: sighting.senderHost,
                                  source: sighting.source, lastSeen: date)
        sightings[unit.id] = Entry(unit: unit, at: now)
    }

    mutating func replace(source: Int, with list: [DiscoveredUnit], at now: Duration) {
        lists[source] = list.map { Entry(unit: $0, at: now) }
    }

    mutating func prune(now: Duration) {
        sightings = sightings.filter { now - $0.value.at < beaconExpiry }
    }

    /// The merged list if it differs from the last one returned (or the first time it is non-empty).
    mutating func takeIfChanged() -> [DiscoveredUnit]? {
        let list = merged()
        if list.sameContent(as: lastEmitted) { return nil }
        lastEmitted = list
        return list
    }

    private static func priority(_ source: DiscoveredUnit.Source) -> Int {
        switch source {
        case .beacon: 0
        case .sweep: 1
        case .manual: 2
        case .demo: 3
        }
    }

    func merged() -> [DiscoveredUnit] {
        let all = Array(sightings.values) + lists.values.flatMap { $0 }
        let ordered = all.sorted {
            let p0 = Self.priority($0.unit.source), p1 = Self.priority($1.unit.source)
            if p0 != p1 { return p0 < p1 }
            return $0.at > $1.at
        }
        var byUUID: [String: DiscoveredUnit] = [:]
        var uuidOrder: [String] = []
        for entry in ordered {
            guard let uuid = entry.unit.uuid else { continue }
            if var existing = byUUID[uuid] {
                if existing.name.isEmpty, !entry.unit.name.isEmpty {
                    existing.name = entry.unit.name
                    byUUID[uuid] = existing
                }
                continue
            }
            byUUID[uuid] = entry.unit
            uuidOrder.append(uuid)
        }
        var result = uuidOrder.compactMap { byUUID[$0] }
        var hosts = Set(result.map(\.host))
        for entry in ordered where entry.unit.uuid == nil {
            guard !hosts.contains(entry.unit.host) else { continue }
            hosts.insert(entry.unit.host)
            result.append(entry.unit)
        }
        return result.sorted {
            let n0 = $0.name.lowercased(), n1 = $1.name.lowercased()
            if n0 != n1 { return n0 < n1 }
            return $0.id < $1.id
        }
    }
}
