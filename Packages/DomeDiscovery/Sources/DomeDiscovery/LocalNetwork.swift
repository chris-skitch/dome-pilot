import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// An IPv4 interface address of this device.
public struct IPv4Interface: Sendable, Equatable {
    public var name: String
    /// Host byte order.
    public var address: UInt32
    /// Host byte order.
    public var netmask: UInt32

    public init(name: String, address: UInt32, netmask: UInt32) {
        self.name = name
        self.address = address
        self.netmask = netmask
    }

    public init?(name: String, address: String, netmask: String) {
        guard let a = LocalNetwork.parse(address), let m = LocalNetwork.parse(netmask) else { return nil }
        self.init(name: name, address: a, netmask: m)
    }

    public var addressString: String { LocalNetwork.format(address) }
    public var prefixLength: Int { netmask.nonzeroBitCount }
}

/// Works out which hosts the subnet sweep should probe.
public enum LocalNetwork {
    /// The sweep never covers more than this many address bits (a /24 at most).
    public static let maximumSweepHostBits = 8

    /// Hosts to sweep on the current Wi-Fi network, or an empty list when there is none.
    public static func currentSweepHosts() -> [String] {
        guard let interface = preferredInterface(from: interfaces()) else { return [] }
        return sweepHosts(for: interface)
    }

    /// The other hosts of `interface`'s subnet, in address order, never including the
    /// interface's own address, the network address or the broadcast address.
    ///
    /// A network larger than /24 (a /16 at home, say) is capped to the /24 that contains
    /// the device's own address: sweeping 65 000 hosts would take far too long and hit
    /// every device on the network, and home routers almost always hand out addresses
    /// from one /24. /31 and /32 give no hosts.
    public static func sweepHosts(for interface: IPv4Interface) -> [String] {
        let prefix = interface.prefixLength
        guard prefix <= 30 else { return [] }
        let cap: UInt32 = ~((1 << UInt32(maximumSweepHostBits)) - 1)
        let mask = prefix < 32 - maximumSweepHostBits ? cap : interface.netmask
        let network = interface.address & mask
        let broadcast = network | ~mask
        guard broadcast > network + 1 else { return [] }
        var hosts: [String] = []
        hosts.reserveCapacity(Int(broadcast - network - 1))
        var host = network + 1
        while host < broadcast {
            if host != interface.address { hosts.append(format(host)) }
            host += 1
        }
        return hosts
    }

    /// Picks the Wi-Fi interface: `en0` first, then other `en*`, then anything else that is
    /// not loopback, cellular (`pdp_ip*`), VPN (`utun*`, `ipsec*`, `ppp*`), AirDrop
    /// (`awdl*`, `llw*`) or link-local (169.254/16).
    public static func preferredInterface(from interfaces: [IPv4Interface]) -> IPv4Interface? {
        let skippedPrefixes = ["lo", "pdp_ip", "utun", "ipsec", "ppp", "awdl", "llw", "gif", "stf", "anpi", "ap"]
        let usable = interfaces.filter { iface in
            guard !skippedPrefixes.contains(where: { iface.name.hasPrefix($0) }) else { return false }
            if iface.address >> 16 == 0xA9FE { return false }        // 169.254.x.x
            if iface.address >> 24 == 127 { return false }
            return iface.netmask != 0
        }
        func rank(_ iface: IPv4Interface) -> Int {
            if iface.name == "en0" { return 0 }
            if iface.name.hasPrefix("en") { return 1 }
            return 2
        }
        return usable.min { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    /// IPv4 addresses of interfaces that are up, running, not loopback and not point-to-point.
    public static func interfaces() -> [IPv4Interface] {
        var result: [IPv4Interface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                  let addr = entry.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = entry.ifa_netmask else { continue }
            let address = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            result.append(IPv4Interface(name: String(cString: entry.ifa_name), address: address, netmask: netmask))
        }
        return result
    }

    static func parse(_ text: String) -> UInt32? {
        guard let normal = ManualEntry.normalizedIPv4(text) else { return nil }
        return normal.split(separator: ".").reduce(UInt32(0)) { ($0 << 8) | UInt32($1)! }
    }

    static func format(_ value: UInt32) -> String {
        "\(value >> 24 & 0xFF).\(value >> 16 & 0xFF).\(value >> 8 & 0xFF).\(value & 0xFF)"
    }
}
