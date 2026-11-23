import SwiftUI
import UniformTypeIdentifiers
import DomeProtocol

/// What the editor is opened with.
struct EditorTarget: Identifiable, Hashable {
    let id = UUID()
    var sequence: SavedSequence
    var isNew: Bool

    static func == (lhs: EditorTarget, rhs: EditorTarget) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct SequencesSection: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    let request: (PendingRun) -> Void

    @State private var editing: EditorTarget?
    @State private var deleting: SavedSequence?
    @State private var importing = false
    @State private var notice: Notice?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { newButton; importButton }
                    VStack(spacing: 12) { newButton; importButton }
                }

                if model.sequences.isEmpty {
                    emptyState
                } else {
                    ForEach(model.sequences) { sequence in
                        SequenceCard(
                            sequence: sequence, connection: connection,
                            run: { request(.sequence(sequence)) },
                            edit: { editing = EditorTarget(sequence: sequence, isNew: false) },
                            duplicate: { duplicate(sequence) },
                            delete: { deleting = sequence })
                    }
                }
            }
            .padding(Theme.spacing)
        }
        .tabBarScrollClearance()
        .accessibilityIdentifier("sequences.list")
        .navigationDestination(item: $editing) { target in
            SequenceEditorView(connection: connection, target: target)
        }
        .alert(
            deleting.map { String(localized: "Delete “\($0.name)”?") } ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { sequence in
            Button("Delete", role: .destructive) { model.delete(sequence) }
                .accessibilityIdentifier("sequences.confirmDelete")
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("This can't be undone.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { result in
            handleImport(result)
        }
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
    }

    private var newButton: some View {
        Button {
            editing = EditorTarget(sequence: SavedSequence(name: newName()), isNew: true)
        } label: {
            Label("New sequence", systemImage: "plus")
        }
        .buttonStyle(PrimaryButtonStyle())
        .accessibilityIdentifier("sequences.new")
    }

    private var importButton: some View {
        Button {
            importing = true
        } label: {
            Label("Open a file", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(SecondaryButtonStyle())
        .accessibilityIdentifier("sequences.import")
    }

    // MARK: Empty state and starters

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A sequence is your own routine: sounds and actions, one after another.")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("sequences.empty")
            Text("Start with one of these")
                .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                .padding(.top, 4)
            ForEach(StarterSequences.all) { starter in
                let preview = starter.make()
                VStack(alignment: .leading, spacing: 6) {
                    Text(starter.name).font(.headline)
                    Text(starter.blurb).font(.subheadline).foregroundStyle(.secondary)
                    Text("\(preview.stepCountText) · \(durationText(preview.totalSeconds))")
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        model.upsert(starter.make())
                    } label: {
                        Label("Add to my sequences", systemImage: "plus.circle")
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("sequences.starter.\(starter.id)")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardBackground()
            }
        }
    }

    // MARK: Actions on a sequence

    private func newName() -> String {
        let base = String(localized: "My sequence")
        let names = Set(model.sequences.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private func duplicate(_ sequence: SavedSequence) {
        let names = Set(model.sequences.map(\.name))
        let base = String(localized: "\(sequence.name) copy")
        var name = base, n = 2
        while names.contains(name) { name = "\(base) \(n)"; n += 1 }
        var copy = sequence
        copy.id = UUID()
        copy.name = name
        copy.steps = sequence.steps.map { SequenceStep(kind: $0.kind, value: $0.value, seconds: $0.seconds) }
        if let index = model.sequences.firstIndex(where: { $0.id == sequence.id }) {
            model.sequences.insert(copy, at: index + 1)
        } else {
            model.upsert(copy)
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure = result {
                notice = Notice(title: String(localized: "Couldn't open that file"),
                                message: String(localized: "Try choosing it again."))
            }
            return
        }
        guard model.sequences.count < SequenceFile.maximumSequences else {
            notice = Notice(title: String(localized: "Too many sequences"),
                            message: String(localized: "Delete one you don't use, then try again."))
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        switch SequenceFile.read(from: url) {
        case .success(let sequence):
            model.upsert(sequence)
            let extra = sequence.movesUnit
                ? String(localized: " It makes your model move around, so you'll be asked before it runs.") : ""
            notice = Notice(title: String(localized: "Added “\(sequence.name)”"),
                            message: String(localized: "It's in your list of sequences.") + extra)
        case .failure(let error):
            notice = Notice(title: String(localized: "Couldn't use that file"), message: error.message)
        }
    }
}

// MARK: - A card

private struct SequenceCard: View {
    let sequence: SavedSequence
    let connection: UnitConnection
    let run: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void

    private var isRunning: Bool { connection.runningSequenceID == sequence.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sequence.name).font(.headline)
            Text("\(sequence.stepCountText) · \(durationText(sequence.totalSeconds))")
                .font(.subheadline).foregroundStyle(.secondary)
            if !sequence.steps.isEmpty {
                Text(sequence.steps.map(\.title).joined(separator: " → "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            tags
            if isRunning { progress } else { buttons }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(tint: isRunning ? Theme.stopRed : nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequence.card.\(sequence.name)")
    }

    @ViewBuilder private var tags: some View {
        if sequence.movesUnit || sequence.loops {
            HStack(spacing: 8) {
                if sequence.movesUnit { tag("Moves around", icon: "figure.walk", colour: Theme.amber) }
                if sequence.loops { tag("Repeats until stopped", icon: "repeat", colour: Theme.cobalt) }
            }
        }
    }

    private func tag(_ text: LocalizedStringKey, icon: String, colour: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(colour.opacity(0.22), in: Capsule())
    }

    private var progress: some View {
        let step = connection.sequenceStep
        let total = sequence.steps.count
        return VStack(alignment: .leading, spacing: 8) {
            if let step, sequence.steps.indices.contains(step) {
                Text("Step \(step + 1) of \(total): \(sequence.steps[step].title)")
                    .font(.subheadline.weight(.semibold))
                ProgressView(value: Double(step + 1), total: Double(total))
            } else {
                Text("Starting…").font(.subheadline.weight(.semibold))
                ProgressView(value: 0)
            }
            Text("Use the Stop button to end it.").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sequence.progress.\(sequence.name)")
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { runButton; editButton; moreMenu }
            VStack(spacing: 10) { runButton; HStack(spacing: 10) { editButton; moreMenu } }
        }
    }

    private var runButton: some View {
        Button(action: run) { Label("Run", systemImage: "play.fill") }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!connection.isConnected || sequence.steps.isEmpty || connection.isBusyMoving)
            .accessibilityIdentifier("sequence.run.\(sequence.name)")
    }

    private var editButton: some View {
        Button(action: edit) { Label("Edit", systemImage: "pencil") }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("sequence.edit.\(sequence.name)")
    }

    private var moreMenu: some View {
        Menu {
            Button(action: duplicate) { Label("Duplicate", systemImage: "plus.square.on.square") }
                .accessibilityIdentifier("sequence.duplicate.\(sequence.name)")
            ShareLink(item: SequenceExport(sequence), preview: SharePreview(sequence.name)) {
                Label("Share as a file", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: delete) { Label("Delete", systemImage: "trash") }
                .accessibilityIdentifier("sequence.delete.\(sequence.name)")
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title2)
                .frame(width: 50, height: 50)
                .background(Theme.cobalt.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .accessibilityLabel("More for \(sequence.name)")
        .accessibilityIdentifier("sequence.more.\(sequence.name)")
    }
}
