import Foundation
import DomeProtocol

/// A unit found on the network, by beacon, by sweep, by manual entry or from the demo unit.
public struct DiscoveredUnit: Sendable, Identifiable, Equatable, Codable {
    public enum Source: String, Sendable, Codable {
        case beacon, sweep, manual, demo
    }

    /// The unit's own uuid when known (beacons and probes report it), else nil.
    public var uuid: String?
    public var name: String
    /// Address to connect to (IPv4 literal or host name).
    public var host: String
    /// True when the unit is acting as its own hotspot (`ap_mode`).
    public var directMode: Bool
    /// Wall-clock time of the last sighting, for display only. Ignored when deciding
    /// whether a scanner's list changed.
    public var lastSeen: Date
    public var source: Source
    /// The provisioning key carried by the beacon after a QR join, if any.
    public var key: String?

    /// The uuid when known, else the host.
    public var id: String { uuid ?? host }

    /// Control and video endpoint at the default ports.
    public var endpoint: UnitEndpoint { UnitEndpoint(host: host) }

    public init(uuid: String?, name: String, host: String, directMode: Bool,
                lastSeen: Date = Date(), source: Source, key: String? = nil) {
        self.uuid = uuid
        self.name = name
        self.host = host
        self.directMode = directMode
        self.lastSeen = lastSeen
        self.source = source
        self.key = key
    }

    /// Builds a unit from a beacon. `senderHost` (the datagram's source address) is used
    /// only when the beacon's own `ip` field is not a usable IPv4 address.
    public init(beacon: Beacon, senderHost: String? = nil, source: Source = .beacon, lastSeen: Date = Date()) {
        let host: String
        if ManualEntry.normalizedIPv4(beacon.ip) != nil {
            host = beacon.ip
        } else {
            host = senderHost ?? beacon.ip
        }
        self.init(uuid: beacon.uuid.isEmpty ? nil : beacon.uuid, name: beacon.name, host: host,
                  directMode: beacon.apMode, lastSeen: lastSeen, source: source, key: beacon.key)
    }

    /// Equality on everything except `lastSeen`.
    func sameContent(as other: DiscoveredUnit) -> Bool {
        uuid == other.uuid && name == other.name && host == other.host
            && directMode == other.directMode && source == other.source && key == other.key
    }
}

extension Array where Element == DiscoveredUnit {
    func sameContent(as other: [DiscoveredUnit]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.sameContent(as: $1) }
    }
}

/// Finds units on the network.
public protocol UnitScanner: Sendable {
    /// Scanning starts with the first iteration and stops when the stream is dropped.
    /// Each call returns an independent stream that yields the current list first
    /// (an empty list when nothing is known yet), then a new list whenever it changes.
    func units() -> AsyncStream<[DiscoveredUnit]>
}

/// A scanner whose list is set by the app: manual entries, or units restored from storage.
public final class ManualUnitSource: UnitScanner, @unchecked Sendable {
    private let broadcaster = StateBroadcaster<[DiscoveredUnit]>([])

    public init(_ units: [DiscoveredUnit] = []) {
        broadcaster.send(units)
    }

    public func units() -> AsyncStream<[DiscoveredUnit]> { broadcaster.stream() }

    public var current: [DiscoveredUnit] { broadcaster.current }

    /// Adds or replaces (by id) a unit.
    public func add(_ unit: DiscoveredUnit) {
        broadcaster.update { list in
            list.removeAll { $0.id == unit.id }
            list.append(unit)
        }
    }

    public func remove(id: String) {
        broadcaster.update { list in list.removeAll { $0.id == id } }
    }

    public func set(_ units: [DiscoveredUnit]) { broadcaster.send(units) }
}
