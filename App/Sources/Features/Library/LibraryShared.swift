import SwiftUI
import UIKit
import DomeProtocol
import DomeSession

// MARK: - Asking before the model travels


/// Something the person asked to run that may need a confirmation first.
enum PendingRun: Identifiable {
    case action(ActionMode)
    case sequence(SavedSequence)

    var id: String {
        switch self {
        case .action(let mode): "action.\(mode.rawValue)"
        case .sequence(let sequence): "sequence.\(sequence.id.uuidString)"
        }
    }

    var movesUnit: Bool {
        switch self {
        case .action(let mode): mode.movesUnit
        case .sequence(let sequence): sequence.movesUnit
        }
    }
}

extension AppModel {
    /// True when `run` makes the model travel and the person has to confirm first:
    /// the first time in this app session, and every time in gentle mode.
    func needsTravelConfirmation(_ run: PendingRun) -> Bool {
        run.movesUnit && (settings.gentleMode || !(active?.travelConfirmed ?? false))
    }
}

extension UnitConnection {
    /// Starts something the person has confirmed (or that needs no confirmation).
    func begin(_ run: PendingRun) {
        Task {
            switch run {
            case .action(let mode): await self.run(mode)
            case .sequence(let sequence): await self.run(sequence)
            }
        }
    }
}

/// The "is the floor clear?" question. Attach once to a screen and set `pending`.
struct TravelConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var pending: PendingRun?
    let perform: (PendingRun) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Is the floor clear?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { run in
            Button("Go ahead") {
                model.active?.travelConfirmed = true
                perform(run)
            }
            .accessibilityIdentifier("travel.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("travel.cancel")
        } message: { _ in
            if model.settings.gentleMode {
                Text("Make sure there's clear floor around your model. It will move by itself. Gentle mode is on, so you'll be asked every time. You can press Stop at any moment.")
            } else {
                Text("Make sure there's clear floor around your model. It will move by itself. You can press Stop at any moment.")
            }
        }
    }
}

extension View {
    func travelConfirmation(pending: Binding<PendingRun?>, perform: @escaping (PendingRun) -> Void) -> some View {
        modifier(TravelConfirmation(pending: pending, perform: perform))
    }
}

// MARK: - Names and times for steps

extension SequenceStep {
    var title: String {
        switch kind {
        case .mode: ActionMode(rawValue: value)?.title ?? String(localized: "Action")
        case .sound: SoundClip.all.first { $0.id == value }?.title ?? String(localized: "Sound")
        }
    }

    var symbol: String {
        switch kind {
        case .mode: ActionMode(rawValue: value)?.symbol ?? "sparkles"
        case .sound: "speaker.wave.2"
        }
    }

    /// Waiting time on top of what the step itself takes.
    var extraSeconds: Double { max(0, seconds - minimumSeconds) }
}

/// "8 sec", "1 min 10 sec", "2 min".
func durationText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    if total < 60 { return String(localized: "\(total) sec") }
    let minutes = total / 60, rest = total % 60
    if rest == 0 { return String(localized: "\(minutes) min") }
    return String(localized: "\(minutes) min \(rest) sec")
}

extension SavedSequence {
    var stepCountText: String {
        steps.count == 1 ? String(localized: "1 step") : String(localized: "\(steps.count) steps")
    }
}

// MARK: - Light haptic feedback

@MainActor
enum LibraryHaptics {
    static func tap(_ enabled: Bool) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - Stop button in the navigation bar

/// Puts the compact stop button in the top trailing slot whenever there is a connection.
struct StopToolbar: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let connection = model.active {
                    StopButton(compact: true) { Task { await connection.emergencyStop() } }
                }
            }
            .withoutToolbarGlass()
        }
    }
}

// MARK: - Connection state in plain words

/// Says, in one line, why things are greyed out. Shows nothing while connected.
struct ConnectionNotice: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection

    var body: some View {
        switch connection.connection {
        case .connected:
            EmptyView()
        case .connecting, .authenticating:
            notice(icon: nil, text: "Connecting to your model…", busy: true)
        case .reconnecting:
            notice(icon: nil, text: "Lost touch with your model. Trying to reconnect…", busy: true)
        case .idle:
            notice(icon: "wifi.slash", text: "Not connected to your model.")
        case .unauthorized:
            notice(icon: "lock.slash", text: "Your model no longer recognises this device.",
                   buttonTitle: "Pair again", id: "notice.pairAgain")
        case .failed:
            notice(icon: "exclamationmark.triangle", text: "Can't reach your model.",
                   buttonTitle: "Choose a model", id: "notice.chooseModel")
        }
    }

    private func notice(icon: String?, text: LocalizedStringKey, busy: Bool = false,
                        buttonTitle: LocalizedStringKey? = nil, id: String = "") -> some View {
        HStack(spacing: 10) {
            if busy { ProgressView() }
            if let icon { Image(systemName: icon).foregroundStyle(Theme.amber) }
            Text(text).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let buttonTitle {
                Button(buttonTitle) { Task { await model.disconnect() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(id)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: buttonTitle == nil ? .combine : .contain)
        .accessibilityIdentifier("connectionNotice")
    }
}

// MARK: - What is running now

/// Shows what the model is doing by itself and a big Stop. Nothing when idle, except a
/// short "Finished" card when a sequence has run to its end (so it does not just vanish).
struct RunningBanner: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    /// A sequence being edited that has not been saved yet.
    var draft: SavedSequence?

    @State private var finishedName: String?
    @State private var finishedTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let content {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(content.title).font(.headline)
                        Text(content.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    StopButton { Task { await connection.emergencyStop() } }
                }
                .padding(12)
                .background(Theme.stopRed.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("running.banner")
            } else if let finishedName {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.good)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Finished").font(.headline)
                        Text("“\(finishedName)” ran to the end.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.good.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                // Keep it apart from the buttons that follow.
                .padding(.bottom, 8)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("running.finished")
            }
        }
        .onChange(of: connection.runningSequenceID) { old, new in
            if new != nil {
                finishedTask?.cancel()
                finishedName = nil
                return
            }
            // A stop (or a lost connection) clears the running sequence before the session
            // reports its end, so the step is still set then. A sequence that ran to its end
            // reports "no step" first.
            guard let old, connection.sequenceStep == nil else { return }
            let sequence = (draft?.id == old ? draft : nil) ?? model.sequences.first { $0.id == old }
            showFinished(sequence?.name ?? String(localized: "Your sequence"))
        }
    }

    private func showFinished(_ name: String) {
        withAnimation { finishedName = name }
        AccessibilityNotification.Announcement(String(localized: "Finished")).post()
        finishedTask?.cancel()
        finishedTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation { finishedName = nil }
        }
    }

    private var content: (title: String, detail: String)? {
        if let id = connection.runningSequenceID {
            let sequence = (draft?.id == id ? draft : nil) ?? model.sequences.first { $0.id == id }
            let name = sequence?.name ?? String(localized: "Your sequence")
            let detail: String
            if let step = connection.sequenceStep, let sequence, sequence.steps.indices.contains(step) {
                detail = String(localized: "Step \(step + 1) of \(sequence.steps.count): \(sequence.steps[step].title)")
            } else {
                detail = String(localized: "Starting…")
            }
            return (String(localized: "Running “\(name)”"), detail)
        }
        if let mode = connection.actionInProgress {
            return (String(localized: "\(mode.title) is running"),
                    String(localized: "Your model is moving by itself. Press Stop to stop it."))
        }
        return nil
    }
}

// MARK: - Error messages

/// Shows `lastError` as a short message at the bottom while this screen is in front,
/// then clears it. Attach to the root of a tab.
struct ErrorBanner: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var visible = false
    @State private var message: String?
    @State private var hideTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.stopRed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, Theme.spacing)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .accessibilityIdentifier("errorBanner")
                        .onTapGesture { dismiss() }
                }
            }
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .onChange(of: model.active?.lastError) { _, new in
                guard visible, let new else { return }
                show(new)
                model.active?.lastError = nil
            }
    }

    private func show(_ text: String) {
        withAnimation { message = text }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func dismiss() {
        withAnimation { message = nil }
    }
}

extension View {
    func errorBanner() -> some View { modifier(ErrorBanner()) }
    func stopToolbar() -> some View { modifier(StopToolbar()) }
}

/// Shown if a tab is ever on screen without a connection.
struct NoConnectionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Not connected", systemImage: "wifi.slash")
        } description: {
            Text("Connect to your model to use this screen.")
        } actions: {
            Button("Choose a model") { Task { await model.disconnect() } }
                .buttonStyle(.borderedProminent)
        }
        .accessibilityIdentifier("library.noConnection")
    }
}

/// A rounded card background used by tiles and sequence cards.
struct CardBackground: ViewModifier {
    var tint: Color?

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .fill(tint?.opacity(0.18) ?? Theme.card)
        )
    }
}

extension View {
    func cardBackground(tint: Color? = nil) -> some View { modifier(CardBackground(tint: tint)) }
}

/// For anything that scrolls inside a tab: lets the last row scroll fully clear of the
/// floating tab bar, which blurs whatever is under it. Apply to each scroll view or list.
struct TabBarScrollClearance: ViewModifier {
    static let room: CGFloat = 56

    func body(content: Content) -> some View {
        content.contentMargins(.bottom, Self.room, for: .scrollContent)
    }
}

extension View {
    func tabBarScrollClearance() -> some View { modifier(TabBarScrollClearance()) }
}

/// Lays tiles out in as many equal columns as fit. Unlike a lazy grid it builds every tile,
/// so VoiceOver and the UI tests can always see all of them (there are never more than a few dozen).
struct TileGrid: Layout {
    var minimum: CGFloat = 150
    var spacing: CGFloat = 12

    private func columns(for width: CGFloat) -> Int {
        max(1, Int(((width + spacing) / (minimum + spacing)).rounded(.down)))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> (columnWidth: CGFloat, heights: [CGFloat], count: Int) {
        let count = columns(for: width)
        let columnWidth = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        var heights: [CGFloat] = []
        var index = 0
        while index < subviews.count {
            let chunk = subviews[index..<min(index + count, subviews.count)]
            heights.append(chunk.map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }.max() ?? 0)
            index += count
        }
        return (columnWidth, heights, count)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimum
        let layout = rows(subviews, width: width)
        let height = layout.heights.reduce(0, +) + spacing * CGFloat(max(0, layout.heights.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for (row, height) in layout.heights.enumerated() {
            for column in 0..<layout.count {
                let index = row * layout.count + column
                guard index < subviews.count else { break }
                let x = bounds.minX + CGFloat(column) * (layout.columnWidth + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: layout.columnWidth, height: height))
            }
            y += height + spacing
        }
    }
}

extension ToolbarContent {
    /// Newer systems draw a glass capsule behind every toolbar item. The Stop button has
    /// its own solid shape, so the capsule shows as a stray outline around it.
    @ToolbarContentBuilder
    func withoutToolbarGlass() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
