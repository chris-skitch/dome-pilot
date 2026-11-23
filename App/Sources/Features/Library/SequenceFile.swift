import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import DomeProtocol

/// Sharing a sequence as a small file, and reading one back in.
///
/// The file is plain JSON with the extension `.domeseq`. It is handed over as generic
/// JSON data, so the app does not register a new document type. Anything read back
/// comes from outside the app, so it is checked strictly and rebuilt from scratch:
/// only known action and sound numbers are accepted, sizes are capped, and every step
/// gets a fresh identity.
enum SequenceFile {
    static let formatName = "dome-pilot-sequence"
    static let currentVersion = 1
    static let maximumBytes = 64 * 1024
    static let maximumSteps = 50
    static let maximumNameLength = 40
    static let maximumExtraSeconds = 600.0
    static let maximumSequences = 50

    private struct Contents: Codable {
        struct Step: Codable {
            var kind: String
            var id: Int
            var extraSeconds: Double?
        }
        var format: String
        var version: Int
        var name: String
        var repeats: Bool?
        var steps: [Step]
    }

    struct ImportError: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    // MARK: Writing

    static func data(for sequence: SavedSequence) -> Data {
        let contents = Contents(
            format: formatName, version: currentVersion, name: sequence.name, repeats: sequence.loops,
            steps: sequence.steps.map { step in
                Contents.Step(kind: step.kind == .mode ? "action" : "sound", id: step.value,
                              extraSeconds: step.extraSeconds)
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(contents)) ?? Data()
    }

    static func fileName(for sequence: SavedSequence) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = String(sequence.name.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Sequence" : String(cleaned.prefix(40))
    }

    // MARK: Reading

    /// Reads and checks a file the person picked. Call inside the security-scoped access.
    static func read(from url: URL) -> Result<SavedSequence, ImportError> {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maximumBytes {
            return .failure(ImportError(String(localized: "That file is too big to be a sequence.")))
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return .failure(ImportError(String(localized: "That file couldn't be opened.")))
        }
        return parse(data)
    }

    static func parse(_ data: Data) -> Result<SavedSequence, ImportError> {
        guard data.count <= maximumBytes else {
            return .failure(ImportError(String(localized: "That file is too big to be a sequence.")))
        }
        let notSequence = ImportError(String(localized: "That file isn't a Dome Pilot sequence."))
        guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
              contents.format == formatName else { return .failure(notSequence) }
        guard contents.version == currentVersion else {
            return .failure(ImportError(String(localized: "That sequence was made with a newer version of Dome Pilot. Update the app and try again.")))
        }

        let name = contents.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(ImportError(String(localized: "That sequence has no name."))) }
        guard name.count <= maximumNameLength, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return .failure(ImportError(String(localized: "That sequence's name isn't valid.")))
        }
        guard !contents.steps.isEmpty else {
            return .failure(ImportError(String(localized: "That sequence has no steps.")))
        }
        guard contents.steps.count <= maximumSteps else {
            return .failure(ImportError(String(localized: "That sequence has too many steps. The most allowed is \(maximumSteps).")))
        }

        var steps: [SequenceStep] = []
        for (index, raw) in contents.steps.enumerated() {
            let number = index + 1
            let kind: SequenceStep.Kind
            switch raw.kind {
            case "action":
                guard ActionMode(rawValue: raw.id) != nil else {
                    return .failure(ImportError(String(localized: "Step \(number) uses an action this version of Dome Pilot doesn't have.")))
                }
                kind = .mode
            case "sound":
                guard SoundClip.all.contains(where: { $0.id == raw.id }) else {
                    return .failure(ImportError(String(localized: "Step \(number) uses a sound this version of Dome Pilot doesn't have.")))
                }
                kind = .sound
            default:
                return .failure(ImportError(String(localized: "Step \(number) isn't something Dome Pilot can do.")))
            }
            let extra = raw.extraSeconds ?? 0
            guard extra.isFinite, extra >= 0, extra <= maximumExtraSeconds else {
                return .failure(ImportError(String(localized: "Step \(number) has an invalid waiting time.")))
            }
            var step = SequenceStep(kind: kind, value: raw.id)
            step.seconds = step.minimumSeconds + extra
            steps.append(step)
        }
        return .success(SavedSequence(name: name, steps: steps, loops: contents.repeats ?? false))
    }
}

/// What the share sheet receives: a `.domeseq` file, exported as JSON data.
struct SequenceExport: Transferable {
    let data: Data
    let fileName: String

    init(_ sequence: SavedSequence) {
        data = SequenceFile.data(for: sequence)
        fileName = SequenceFile.fileName(for: sequence)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { export in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("sequence-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(export.fileName).appendingPathExtension("domeseq")
            try export.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
