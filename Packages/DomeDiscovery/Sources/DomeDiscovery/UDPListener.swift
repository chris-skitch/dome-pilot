import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A UDP socket bound to one port, read on a private dispatch queue (never on the
/// cooperative pool). Receives broadcast and unicast datagrams. Every failure is reported
/// through `onFailure`; nothing is thrown.
final class UDPListener: @unchecked Sendable {
    private let bindAddress: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "dome.discovery.udp")
    private let onDatagram: @Sendable (Data, String?) -> Void
    private let onFailure: @Sendable (String) -> Void
    private let lock = NSLock()
    private var source: DispatchSourceRead?

    init(bindAddress: String, port: UInt16,
         onDatagram: @escaping @Sendable (Data, String?) -> Void,
         onFailure: @escaping @Sendable (String) -> Void) {
        self.bindAddress = bindAddress
        self.port = port
        self.onDatagram = onDatagram
        self.onFailure = onFailure
    }

    /// Opens and binds the socket. Returns false (and reports why) when that fails.
    @discardableResult
    func start() -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, bindAddress, &addr.sin_addr) == 1 else {
            onFailure("invalid bind address \(bindAddress)")
            return false
        }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            onFailure("socket() failed: errno \(errno)")
            return false
        }
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, size)
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, size)
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, size)
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            onFailure("bind \(bindAddress):\(port) failed: errno \(code)")
            return false
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain(fd) }
        source.setCancelHandler { close(fd) }
        lock.lock()
        self.source = source
        lock.unlock()
        source.resume()
        return true
    }

    func stop() {
        lock.lock()
        let source = self.source
        self.source = nil
        lock.unlock()
        source?.cancel()
    }

    private func drain(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &fromLength)
                    }
                }
            }
            if count < 0 {
                let code = errno
                if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return }
                stop()
                onFailure("recvfrom failed: errno \(code)")
                return
            }
            onDatagram(Data(buffer[0..<count]), Self.describe(from.sin_addr))
        }
    }

    private static func describe(_ address: in_addr) -> String? {
        var address = address
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
