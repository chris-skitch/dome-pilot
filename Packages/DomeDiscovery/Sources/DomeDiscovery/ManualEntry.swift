import Foundation
import DomeProtocol

/// Validation for a host typed by the person (the "enter address" field).
public enum ManualEntry {
    /// Parses a typed IPv4 address or host name and returns it normalised, or nil when it
    /// cannot be a unit address.
    ///
    /// Accepted and cleaned up: surrounding whitespace, a `ws://` / `http://` scheme, a
    /// trailing `/`, the control port `:8887`, leading zeros in IPv4 octets
    /// (`192.168.001.010` → `192.168.1.10`), upper case and a trailing dot in host names.
    /// Rejected: empty text, other ports, paths, IPv6, `0.x.x.x`, multicast and broadcast
    /// addresses, dotted numbers that are not a valid IPv4 address (`192.168.1.300`), and
    /// host names with characters outside letters, digits, `-` and `.`.
    /// `127.0.0.1` is allowed so the network simulator on the Mac can be reached.
    public static func normalizedHost(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["ws://", "http://"] where s.hasPrefix(scheme) {
            s.removeFirst(scheme.count)
        }
        if s.hasSuffix("/") { s.removeLast() }
        if s.contains("/") || s.contains("[") || s.contains("@") { return nil }
        if let colon = s.firstIndex(of: ":") {
            let port = s[s.index(after: colon)...]
            guard port == String(ProtocolConstants.controlPort) else { return nil }
            s = String(s[..<colon])
        }
        guard !s.isEmpty else { return nil }

        // Anything made only of digits and dots must be a valid IPv4 address.
        if s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
            guard let ip = normalizedIPv4(s) else { return nil }
            let first = Int(ip.split(separator: ".")[0]) ?? 0
            if first == 0 || first >= 224 { return nil }
            return ip
        }
        return normalizedHostName(s)
    }

    /// A dotted-quad IPv4 address with every octet 0…255, normalised; nil otherwise.
    public static func normalizedIPv4(_ text: String) -> String? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), (0...255).contains(value) else { return nil }
            octets.append(value)
        }
        return octets.map(String.init).joined(separator: ".")
    }

    private static func normalizedHostName(_ text: String) -> String? {
        var s = text
        if s.hasSuffix(".") { s.removeLast() }
        guard !s.isEmpty, s.count <= 253 else { return nil }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard (1...63).contains(label.count),
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
                  label.first != "-", label.last != "-" else { return nil }
        }
        return s
    }
}
