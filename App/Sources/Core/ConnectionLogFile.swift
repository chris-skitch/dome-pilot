import Foundation
import DomeSession

/// A small file of connection events kept on the device, so a dropped connection can be
/// looked into afterwards. The in-memory diagnostics log is lost when the app closes.
///
/// It holds the session's own notes (connecting to which local address, connected, lost
/// and why, stops and their reason, a sequence or action starting or being held back) and
/// camera state changes. No driving commands and no camera pictures. Lines go through the
/// same redaction as the Diagnostics screen. The file stays on the device (and in its
/// backups); nothing in the app sends it anywhere. It is capped at `limit` bytes.
actor ConnectionLogFile {
    static let shared = ConnectionLogFile()
    static let limit = 400_000

    static var url: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        return folder.appendingPathComponent("connection.log")
    }

    private static let stamp: Date.FormatStyle = .dateTime.year().month(.twoDigits).day(.twoDigits)
        .hour(.twoDigits(amPM: .omitted)).minute().second().secondFraction(.fractional(3))

    private var handle: FileHandle?

    func write(_ text: String, at date: Date = Date()) {
        let line = "\(date.formatted(Self.stamp)) \(DiagnosticsText.redacted(text))\n"
        guard let data = line.data(using: .utf8), let handle = open() else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
        trimIfNeeded()
    }

    private func open() -> FileHandle? {
        if let handle { return handle }
        let url = Self.url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forUpdating: url)
        return handle
    }

    /// Keeps the newest half once the file passes the limit.
    private func trimIfNeeded() {
        guard let handle, let size = try? handle.offset(), size > UInt64(Self.limit) else { return }
        try? handle.seek(toOffset: size - UInt64(Self.limit / 2))
        let tail = (try? handle.readToEnd()) ?? Data()
        let start = tail.firstIndex(of: 0x0A).map { $0 + 1 } ?? tail.startIndex
        try? handle.truncate(atOffset: 0)
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: tail[start...])
    }
}
