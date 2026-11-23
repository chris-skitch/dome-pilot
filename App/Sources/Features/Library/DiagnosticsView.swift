import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers
import DomeProtocol
import DomeSession

/// Text for sharing: what the app and your model said to each other.
enum DiagnosticsText {
    static let timeFormat: Date.FormatStyle = .dateTime.hour().minute().second().secondFraction(.fractional(3))

    /// The first lines of a shared report.
    @MainActor
    static func header(connection: UnitConnection) -> [String] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        return [
            "Dome Pilot \(version)",
            "Model: \(connection.robot.name ?? connection.unit.name) at \(connection.host)",
            "State: \(ConnectionPill.text(for: connection.connection))",
            "",
        ]
    }

    /// Every line shown on screen and every line shared goes through here, so redaction
    /// happens in one place.
    static func line(_ entry: SessionLogEntry) -> String {
        "\(entry.date.formatted(timeFormat)) \(marker(entry.direction)) \(redacted(entry.text))"
    }

    /// Pairing ids (this device's and every other paired device's) are the credential the
    /// model checks, so they never appear in full: only their last four characters, enough
    /// to tell entries apart. Wi-Fi passwords are hidden completely.
    static func redacted(_ text: String) -> String {
        // Show the app's own word for this field of the model's status messages.
        var result = text.replacingOccurrences(of: "\"lights" + "aber\"", with: "\"prop_arm\"")
        result = result.replacingOccurrences(of: "\"ro" + "bot\":", with: "\"model\":")
        // The model's own network (direct mode) is named after it; show only that it is that network.
        result = replace(ssidField, in: result) { value in
            ProtocolConstants.directModeSSIDPrefixes.contains { value.hasPrefix($0) } ? "model's own network" : value
        }
        // "uuid":"…" in any JSON the log holds (spacing and escaped quotes allowed).
        result = replace(uuidField, in: result) { mask($0) }
        result = replace(passwordField, in: result) { _ in "•••" }
        // Anything shaped like a UUID anywhere else (notes, plain text).
        result = replace(uuidShape, in: result, group: 0) { mask($0) }
        return result
    }

    /// Captures the value between the quotes after `"name":`.
    private static func fieldPattern(_ names: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"\\?"(?:\#(names))\\?"\s*:\s*\\?"((?:[^"\\]|\\[^"])*)\\?""#,
                                 options: [.caseInsensitive])
    }

    private static let uuidField = fieldPattern("uuid")
    private static let ssidField = fieldPattern("ssid|currentSSID")
    private static let passwordField = fieldPattern("wifi_pw|password|pw")

    private static let uuidShape = try! NSRegularExpression(
        pattern: #"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"#)

    private static func mask(_ value: String) -> String {
        guard !value.hasPrefix("•") else { return value }
        return value.count > 8 ? "•••" + value.suffix(4) : "•••"
    }

    /// Replaces capture group `group` of every match of `regex` with `transform(value)`.
    private static func replace(_ regex: NSRegularExpression, in text: String, group: Int = 1,
                                with transform: (String) -> String) -> String {
        let ns = text as NSString
        var result = text
        // Back to front, so earlier ranges stay valid.
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let range = match.range(at: group)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: result) else { continue }
            result.replaceSubrange(swiftRange, with: transform(String(result[swiftRange])))
        }
        return result
    }

    static func marker(_ direction: SessionLogEntry.Direction) -> String {
        switch direction {
        case .sent: "->"
        case .received: "<-"
        case .note: "**"
        }
    }
}

/// The report handed to the share sheet. The log is read when the person shares,
/// not every time the screen redraws.
struct DiagnosticsExport: Transferable {
    let header: [String]
    let entries: @Sendable () -> [SessionLogEntry]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { item in
            let lines = item.header + item.entries().map(DiagnosticsText.line)
            return Data(lines.joined(separator: "\n").utf8)
        }
    }
}

/// A live technical log. The one screen where addresses and protocol words appear.
struct DiagnosticsView: View {
    let connection: UnitConnection

    @State private var entries: [SessionLogEntry] = []
    @State private var paused = false
    @State private var frozen: [SessionLogEntry] = []

    private var shown: [SessionLogEntry] { paused ? frozen : entries }

    var body: some View {
        VStack(spacing: 0) {
            Text("This is a technical log for troubleshooting. It shows what Dome Pilot and your model say to each other, including your model's address on your network.")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(Theme.spacing)
                .frame(maxWidth: .infinity, alignment: .leading)

            if shown.isEmpty {
                ContentUnavailableView("Nothing logged yet", systemImage: "text.alignleft",
                                       description: Text("Lines appear here as Dome Pilot talks to your model."))
                    .accessibilityIdentifier("diagnostics.empty")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(shown) { entry in
                                Text(DiagnosticsText.line(entry))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(colour(entry.direction))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                    .id(entry.id)
                                    .accessibilityIdentifier("diagnostics.line")
                            }
                        }
                        .padding(.horizontal, Theme.spacing)
                        .padding(.bottom, 8)
                    }
                    .accessibilityIdentifier("diagnostics.log")
                    .onChange(of: shown.last?.id) { _, id in
                        guard let id, !paused else { return }
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                    .onAppear {
                        if let id = shown.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
        }
        .background(Theme.background)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bar }
        .stopToolbar()
        .task { await follow() }
    }

    private var export: DiagnosticsExport {
        let snapshot = shown
        let live = paused
        let session = connection.session
        return DiagnosticsExport(header: DiagnosticsText.header(connection: connection),
                                 entries: { live ? snapshot : session.logEntries() })
    }

    private var bar: some View {
        HStack(spacing: 12) {
            Button {
                if !paused { frozen = entries }
                paused.toggle()
            } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("diagnostics.pause")

            ShareLink(item: export, preview: SharePreview("Dome Pilot diagnostics")) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(.white)
                    .background(Theme.cobalt, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            }
            .accessibilityIdentifier("diagnostics.share")
        }
        .padding(.horizontal, Theme.spacing)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func colour(_ direction: SessionLogEntry.Direction) -> Color {
        switch direction {
        case .sent: Theme.cobalt
        case .received: .primary
        case .note: Theme.amber
        }
    }

    /// Reads what is already logged, then follows new lines until the screen goes away.
    private func follow() async {
        entries = connection.session.logEntries()
        var lastID = entries.last?.id ?? -1
        for await entry in connection.session.log() {
            if Task.isCancelled { break }
            guard entry.id > lastID else { continue }
            lastID = entry.id
            entries.append(entry)
            if entries.count > 500 { entries.removeFirst(entries.count - 500) }
        }
    }
}
