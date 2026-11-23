import SwiftUI
import DomeProtocol

/// Plain-language groups for the built-in actions.
enum ActionGroup: CaseIterable, Identifiable {
    case movesAround, armsAndGadgets, lightsAndDisplays

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .movesAround: "Moves around"
        case .armsAndGadgets: "Arms and gadgets"
        case .lightsAndDisplays: "Lights and displays"
        }
    }

    var note: LocalizedStringKey? {
        switch self {
        case .movesAround: "Your model drives or turns on the floor. Keep the area around it clear."
        default: nil
        }
    }

    var modes: [ActionMode] {
        let arms: [ActionMode] = [.propArm, .utilityArm, .shakeHead]
        switch self {
        case .movesAround: return ActionMode.allCases.filter(\.movesUnit)
        case .armsAndGadgets: return arms
        case .lightsAndDisplays: return ActionMode.allCases.filter { !$0.movesUnit && !arms.contains($0) }
        }
    }
}

struct ActionsSection: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    let request: (PendingRun) -> Void
    @State private var justSent: ActionMode?
    @State private var clearTask: Task<Void, Never>?


    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(ActionGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        if let note = group.note {
                            Text(note).font(.footnote).foregroundStyle(.secondary)
                        }
                        TileGrid {
                            ForEach(group.modes) { mode in
                                ActionTile(mode: mode,
                                           isRunning: connection.actionInProgress == mode,
                                           justSent: justSent == mode,
                                           enabled: isEnabled(mode)) { tapped(mode) }
                            }
                        }
                    }
                }
            }
            .padding(Theme.spacing)
        }
        .tabBarScrollClearance()
        .accessibilityIdentifier("actions.list")
    }

    private func isEnabled(_ mode: ActionMode) -> Bool {
        guard connection.isConnected else { return false }
        return !(mode.movesUnit && connection.isBusyMoving)
    }

    private func tapped(_ mode: ActionMode) {
        if mode.movesUnit {
            request(.action(mode))
        } else {
            LibraryHaptics.tap(model.settings.haptics)
            connection.begin(.action(mode))
            justSent = mode
            clearTask?.cancel()
            clearTask = Task {
                try? await Task.sleep(for: .seconds(2.5))
                if !Task.isCancelled { justSent = nil }
            }
        }
    }
}

private struct ActionTile: View {
    let mode: ActionMode
    let isRunning: Bool
    let justSent: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: isRunning ? "waveform" : (justSent ? "checkmark.circle.fill" : mode.symbol))
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(justSent ? Theme.good : Theme.cobalt)
                    .frame(height: 36)
                    .contentTransition(.symbolEffect(.replace))
                Text(mode.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(mode.blurb)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isRunning {
                    Text("Running").font(.caption.weight(.semibold)).foregroundStyle(Theme.stopRed)
                } else if justSent {
                    Text("Sent").font(.caption.weight(.semibold)).foregroundStyle(Theme.good)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 104)
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .cardBackground(tint: isRunning ? Theme.stopRed : nil)
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(enabled || isRunning ? 1 : 0.4)
        .disabled(!enabled)
        .animation(.default, value: justSent)
        .accessibilityLabel(mode.title)
        .accessibilityValue(isRunning ? Text("Running") : (justSent ? Text("Sent") : Text("")))
        .accessibilityHint(mode.movesUnit ? Text("\(mode.blurb) Your model moves around") : Text(mode.blurb))
        .accessibilityIdentifier("action.\(mode.key)")
    }
}
