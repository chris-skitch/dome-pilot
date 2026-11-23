import SwiftUI
import DomeProtocol

/// Build or change one sequence. Nothing is saved until the person taps "Save sequence".
struct SequenceEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let connection: UnitConnection
    let target: EditorTarget

    @State private var draft: SavedSequence
    @State private var editMode: EditMode = .inactive
    @State private var addingStep = false
    @State private var confirmDiscard = false
    @State private var pending: PendingRun?
    @FocusState private var nameFocused: Bool

    init(connection: UnitConnection, target: EditorTarget) {
        self.connection = connection
        self.target = target
        _draft = State(initialValue: target.sequence)
    }

    private var reordering: Bool { editMode == .active }
    private var hasChanges: Bool { draft != target.sequence }
    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmedName.isEmpty && !draft.steps.isEmpty }
    private var isTrying: Bool { connection.runningSequenceID == draft.id }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                ConnectionNotice(connection: connection)
                RunningBanner(connection: connection, draft: draft)
            }
            .padding(.horizontal, Theme.spacing)
            .padding(.top, 6)

            List {
                nameSection
                stepsSection
                optionsSection
            }
            .environment(\.editMode, $editMode)
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("sequenceEditor.list")
        }
        .background(Theme.background)
        .navigationTitle(target.isNew ? "New sequence" : "Edit sequence")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") {
                    if hasChanges { confirmDiscard = true } else { dismiss() }
                }
                .accessibilityIdentifier("sequenceEditor.cancel")
            }
        }
        .stopToolbar()
        .safeAreaInset(edge: .bottom) { saveBar }
        .alert("Throw away your changes?", isPresented: $confirmDiscard) {
            Button("Throw away changes", role: .destructive) { dismiss() }
                .accessibilityIdentifier("sequenceEditor.discard")
            Button("Keep editing", role: .cancel) {}
        }
        .sheet(isPresented: $addingStep) {
            StepPicker(stepCount: draft.steps.count) { step in
                draft.steps.append(step)
            }
        }
        .travelConfirmation(pending: $pending) { connection.begin($0) }
    }

    // MARK: Sections

    /// Drawn as an obvious text box (label, outline, pencil, clear button) because first-time
    /// users did not see that the name could be changed.
    private var nameSection: some View {
        Section {
            HStack(spacing: 10) {
                Text("Name")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Name", text: $draft.name, prompt: Text("Type a name"))
                    .font(.body.weight(.medium))
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onChange(of: draft.name) { _, new in
                        if new.count > SequenceFile.maximumNameLength {
                            draft.name = String(new.prefix(SequenceFile.maximumNameLength))
                        }
                    }
                    .accessibilityIdentifier("sequenceEditor.name")
                if draft.name.isEmpty {
                    Image(systemName: "pencil")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                } else {
                    Button {
                        draft.name = ""
                        nameFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear the name")
                    .accessibilityIdentifier("sequenceEditor.clearName")
                }
            }
            .padding(.leading, 12)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(nameFocused ? Theme.cobalt : Color.secondary.opacity(0.4), lineWidth: nameFocused ? 2 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { nameFocused = true }
            .listRowInsets(EdgeInsets(top: 8, leading: Theme.spacing, bottom: 8, trailing: Theme.spacing))
        } footer: {
            Text("Tap the name to change it.")
        }
    }

    private var stepsSection: some View {
        Section {
            if draft.steps.isEmpty {
                Text("No steps yet. Add the first one below.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sequenceEditor.noSteps")
            }
            ForEach(Array(draft.steps.enumerated()), id: \.element.id) { index, step in
                StepRow(number: index + 1, step: step, compact: reordering,
                        setExtra: { setExtra($0, for: step.id) })
                    .contextMenu {
                        Button { move(step.id, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }
                            .disabled(index == 0)
                        Button { move(step.id, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }
                            .disabled(index == draft.steps.count - 1)
                        Button(role: .destructive) { remove(step.id) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .accessibilityAction(named: "Move up") { move(step.id, by: -1) }
                    .accessibilityAction(named: "Move down") { move(step.id, by: 1) }
                    .accessibilityIdentifier("sequenceEditor.step.\(index)")
            }
            .onMove { draft.steps.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { draft.steps.remove(atOffsets: $0) }

            Button {
                nameFocused = false
                addingStep = true
            } label: {
                Label("Add a step", systemImage: "plus.circle.fill").font(.headline)
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("sequenceEditor.addStep")
        } header: {
            HStack {
                Text("Steps")
                Spacer()
                if draft.steps.count > 1 {
                    Button(reordering ? "Done" : "Reorder") {
                        withAnimation { editMode = reordering ? .inactive : .active }
                    }
                    .textCase(nil)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("sequenceEditor.reorder")
                }
            }
        } footer: {
            if !draft.steps.isEmpty {
                Text("Total time: \(durationText(draft.totalSeconds)). Swipe a step to remove it, or press and hold it for more choices.")
            }
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("Repeat until stopped", isOn: $draft.loops)
                .accessibilityIdentifier("sequenceEditor.loops")
        } footer: {
            Text(draft.loops
                 ? "Your model keeps going round and round until you press Stop."
                 : "Your model does each step once, then finishes.")
        }
    }

    /// Try it and Save sit together in the pinned bar, so neither is below the fold.
    @ViewBuilder
    private var tryButton: some View {
        if isTrying {
            Button {
                Task { await connection.emergencyStop() }
            } label: {
                Label("Stop trying", systemImage: "stop.fill")
            }
            .buttonStyle(PrimaryButtonStyle(tint: Theme.stopRed))
            .accessibilityIdentifier("sequenceEditor.stopTry")
        } else {
            Button(action: tryIt) {
                Label("Try it", systemImage: "play.fill")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(!connection.isConnected || draft.steps.isEmpty || connection.isBusyMoving)
            .accessibilityIdentifier("sequenceEditor.try")
        }
    }

    private var saveButton: some View {
        Button("Save sequence") { save() }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSave)
            .accessibilityIdentifier("sequenceEditor.save")
    }

    /// One line under the buttons: why Save or Try it is unavailable, or what Try it does.
    private var barHint: String? {
        if !canSave {
            return trimmedName.isEmpty ? String(localized: "Give your sequence a name to save it.")
                                       : String(localized: "Add at least one step to save it.")
        }
        if !connection.isConnected { return String(localized: "Connect to your model to try this.") }
        if draft.movesUnit { return String(localized: "This sequence moves your model around. You'll be asked before it starts.") }
        return String(localized: "Try it runs the sequence now, without saving it.")
    }

    private var saveBar: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    tryButton.frame(maxWidth: 170)
                    saveButton
                }
                VStack(spacing: 8) {
                    tryButton
                    saveButton
                }
            }
            if let barHint {
                Text(barHint)
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.spacing)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Changes

    private func setExtra(_ extra: Double, for id: UUID) {
        guard let index = draft.steps.firstIndex(where: { $0.id == id }) else { return }
        // A step can never be shorter than the action or sound itself.
        draft.steps[index].seconds = draft.steps[index].minimumSeconds + max(0, extra)
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = draft.steps.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard draft.steps.indices.contains(target) else { return }
        withAnimation { draft.steps.swapAt(index, target) }
    }

    private func remove(_ id: UUID) {
        withAnimation { draft.steps.removeAll { $0.id == id } }
    }

    private func save() {
        draft.name = trimmedName
        model.upsert(draft)
        dismiss()
    }

    private func tryIt() {
        nameFocused = false
        let run = PendingRun.sequence(draft)
        LibraryHaptics.tap(model.settings.haptics)
        if model.needsTravelConfirmation(run) { pending = run } else { connection.begin(run) }
    }
}

// MARK: - One step

private struct StepRow: View {
    let number: Int
    let step: SequenceStep
    let compact: Bool
    let setExtra: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("\(number)")
                    .font(.subheadline.weight(.bold)).monospacedDigit()
                    .frame(width: 28, height: 28)
                    .background(Theme.cobalt.opacity(0.15), in: Circle())
                    .accessibilityHidden(true)
                Image(systemName: step.symbol).foregroundStyle(Theme.cobalt).frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title).font(.headline)
                    Text(timeText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if step.movesUnit {
                    Image(systemName: "figure.walk").foregroundStyle(Theme.amber)
                        .accessibilityLabel("Moves around")
                }
            }
            if !compact {
                Stepper(value: Binding(get: { step.extraSeconds }, set: { setExtra($0) }), in: 0...120, step: 1) {
                    Text(step.extraSeconds < 0.5 ? "Pause after this step: none"
                         : "Pause after this step: \(durationText(step.extraSeconds))")
                        .font(.subheadline)
                }
                .accessibilityIdentifier("sequenceEditor.wait")
            }
        }
        .padding(.vertical, 4)
    }

    private var timeText: String {
        let own = durationText(step.minimumSeconds)
        return step.extraSeconds < 0.5
            ? String(localized: "Takes \(own)")
            : String(localized: "Takes \(own), lasts \(durationText(step.effectiveSeconds)) in all")
    }
}

// MARK: - Picking a step

/// A list of every action and sound. Tapping adds it; the sheet stays open so several
/// steps can be added in a row.
private struct StepPicker: View {
    @Environment(\.dismiss) private var dismiss
    /// Steps in the sequence now (it updates as steps are added).
    let stepCount: Int
    let add: (SequenceStep) -> Void
    @State private var kind: SequenceStep.Kind = .mode
    @State private var added: [String] = []
    /// How many times each row has been added while the sheet is open, by row identifier.
    @State private var addedCounts: [String: Int] = [:]
    /// The row that was just added: its plus shows a tick for a moment.
    @State private var justAdded: String?
    @State private var tickTask: Task<Void, Never>?

    private var full: Bool { stepCount >= SequenceFile.maximumSteps }
    private var countText: String {
        stepCount == 1 ? String(localized: "1 step") : String(localized: "\(stepCount) steps")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Type of step", selection: $kind) {
                    Text("Actions").tag(SequenceStep.Kind.mode)
                    Text("Sounds").tag(SequenceStep.Kind.sound)
                }
                .pickerStyle(.segmented)
                .padding(Theme.spacing)
                .accessibilityIdentifier("stepPicker.kind")

                List {
                    Section {
                        if kind == .mode {
                            ForEach(ActionMode.allCases) { mode in
                                row(SequenceStep(kind: .mode, value: mode.rawValue),
                                    title: mode.title, symbol: mode.symbol, moves: mode.movesUnit,
                                    id: "stepPicker.action.\(mode.key)")
                            }
                        } else {
                            ForEach(SoundClip.all) { clip in
                                row(SequenceStep(kind: .sound, value: clip.id),
                                    title: clip.title, symbol: "speaker.wave.2", moves: false,
                                    id: "stepPicker.sound.\(clip.id)")
                            }
                        }
                    } footer: {
                        if full {
                            Text("A sequence can have up to \(SequenceFile.maximumSteps) steps.")
                        } else if let last = added.last {
                            Text("Added “\(last)”. \(added.count) added so far. Tap Done when you've finished.")
                                .accessibilityIdentifier("stepPicker.added")
                        } else {
                            Text("Tap something to add it as the next step. You can add as many as you like.")
                        }
                    }
                }
                .accessibilityIdentifier("stepPicker.list")
            }
            .navigationTitle("Add a step")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .font(.headline)
                        .accessibilityIdentifier("stepPicker.done")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Add a step").font(.headline)
                        Text("\(countText) in this sequence")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stepCount > 0 ? Theme.cobalt : .secondary)
                            .contentTransition(.numericText())
                            .animation(.default, value: stepCount)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("stepPicker.count")
                }
            }
            .stopToolbar()
        }
        .presentationDetents([.large])
    }

    private func row(_ step: SequenceStep, title: String, symbol: String, moves: Bool, id: String) -> some View {
        let times = addedCounts[id, default: 0]
        let ticked = justAdded == id
        return Button {
            add(step)
            added.append(title)
            addedCounts[id, default: 0] += 1
            withAnimation(.snappy) { justAdded = id }
            tickTask?.cancel()
            tickTask = Task {
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                withAnimation { justAdded = nil }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Theme.cobalt).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text("Takes \(durationText(step.minimumSeconds))")
                        if moves { Text("· Moves around").foregroundStyle(Theme.amber) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if times > 0 {
                    Text("Added ×\(times)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.good)
                        .contentTransition(.numericText())
                }
                Image(systemName: ticked ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title3)
                    .foregroundStyle(ticked ? Theme.good : Theme.cobalt)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 30)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(full)
        .accessibilityLabel(title)
        .accessibilityValue(times == 0 ? Text("") : times == 1 ? Text("Added once") : Text("Added \(times) times"))
        .accessibilityHint("Adds this as a step")
        .accessibilityIdentifier(id)
    }
}
