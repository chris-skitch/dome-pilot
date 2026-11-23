import Foundation
import DomeProtocol

/// Finds units without beacons by probing port 8887 on every other host of the local
/// subnet with `probeUnit`. This needs no entitlement, so it is the fallback when the
/// beacon listener cannot receive broadcasts.
///
/// Gentle by design, because the unit rate-limits connection attempts:
/// - at most `maxConcurrent` (16) probes at once, each with a short connect timeout (1 s);
/// - one pass over the hosts, then `pauseBetweenPasses` (15 s) before the next;
/// - each host at most once per pass (duplicates in the host list are dropped);
/// - hosts in `exclude()` (checked just before each probe) are never contacted. A unit
///   previously found at an excluded host stays in the list, since the app is talking to it;
/// - the sweep covers at most a /24 (see `LocalNetwork.sweepHosts(for:)`).
///
/// The list grows as units answer. At the end of each pass, units that pass did not find
/// are dropped, so a unit that went away disappears after one full sweep cycle.
public struct SubnetSweeper: UnitScanner {
    private let transportFactory: any TransportFactory
    private let exclude: @Sendable () -> Set<String>
    private let clock: any Clock<Duration>
    private let port: Int
    private let maxConcurrent: Int
    private let connectTimeout: Duration
    private let replyTimeout: Duration
    private let pauseBetweenPasses: Duration
    private let hosts: @Sendable () -> [String]

    /// - Parameter hosts: the hosts to probe, re-read at the start of every pass. Defaults to
    ///   the current Wi-Fi subnet; tests inject a fixed list.
    public init(transportFactory: any TransportFactory,
                exclude: @escaping @Sendable () -> Set<String> = { [] },
                clock: any Clock<Duration> = ContinuousClock(),
                port: Int = ProtocolConstants.controlPort,
                maxConcurrent: Int = 16,
                connectTimeout: Duration = ProbeDefaults.connectTimeout,
                replyTimeout: Duration = ProbeDefaults.replyTimeout,
                pauseBetweenPasses: Duration = .seconds(15),
                hosts: @escaping @Sendable () -> [String] = { LocalNetwork.currentSweepHosts() }) {
        self.transportFactory = transportFactory
        self.exclude = exclude
        self.clock = clock
        self.port = port
        self.maxConcurrent = max(1, maxConcurrent)
        self.connectTimeout = connectTimeout
        self.replyTimeout = replyTimeout
        self.pauseBetweenPasses = pauseBetweenPasses
        self.hosts = hosts
    }

    public func units() -> AsyncStream<[DiscoveredUnit]> {
        let sweeper = self
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuation.yield([])
            let task = Task {
                await sweeper.run { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(emit: @escaping @Sendable ([DiscoveredUnit]) -> Void) async {
        let time = TimeSource(clock)
        var previous: [String: DiscoveredUnit] = [:]
        var lastEmitted: [DiscoveredUnit] = []
        func publish(_ list: [DiscoveredUnit]) {
            let sorted = Self.sorted(list)
            guard !sorted.sameContent(as: lastEmitted) else { return }
            lastEmitted = sorted
            emit(sorted)
        }

        while !Task.isCancelled {
            var seen = Set<String>()
            let passHosts = hosts().filter { seen.insert($0).inserted }
            var found: [String: DiscoveredUnit] = [:]
            var probed = Set<String>()
            var excluded = Set<String>()

            await withTaskGroup(of: (String, DiscoveredUnit?).self) { group in
                var queue = passHosts[...]
                var running = 0
                while true {
                    while running < maxConcurrent, let host = queue.popFirst() {
                        if exclude().contains(host) {
                            excluded.insert(host)
                            continue
                        }
                        running += 1
                        let factory = transportFactory, port = self.port
                        let connectTimeout = self.connectTimeout, replyTimeout = self.replyTimeout
                        group.addTask {
                            let unit = await probe(host: host, port: port, transportFactory: factory, time: time,
                                                   connectTimeout: connectTimeout, replyTimeout: replyTimeout,
                                                   source: .sweep)
                            return (host, unit)
                        }
                    }
                    guard let (host, unit) = await group.next() else { break }
                    running -= 1
                    probed.insert(host)
                    if let unit {
                        found = found.filter { $0.value.host != host }
                        found[unit.id] = unit
                    }
                    if Task.isCancelled { continue }
                    let carried = previous.values.filter { !probed.contains($0.host) && found[$0.id] == nil }
                    publish(Array(found.values) + carried)
                }
            }
            if Task.isCancelled { return }

            for unit in previous.values where excluded.contains(unit.host) && found[unit.id] == nil {
                found[unit.id] = unit
            }
            previous = found
            publish(Array(found.values))

            do { try await time.sleep(pauseBetweenPasses) } catch { return }
        }
    }

    private static func sorted(_ list: [DiscoveredUnit]) -> [DiscoveredUnit] {
        list.sorted {
            let n0 = $0.name.lowercased(), n1 = $1.name.lowercased()
            if n0 != n1 { return n0 < n1 }
            return $0.id < $1.id
        }
    }
}
