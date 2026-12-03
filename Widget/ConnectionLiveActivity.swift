import ActivityKit
import SwiftUI
import WidgetKit

/// While Dome Pilot is connected: the model's battery on the Lock Screen and in the
/// Dynamic Island.
struct ConnectionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ConnectionActivityAttributes.self) { context in
            LockScreenView(name: context.attributes.modelName, state: context.state,
                           stale: context.isStale)
                .activityBackgroundTint(WidgetPalette.navy)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(context.attributes.modelName).lineLimit(1)
                    } icon: {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .foregroundStyle(state.connected ? WidgetPalette.good : .secondary)
                    }
                    .font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    LevelText(state: state).font(.title2.weight(.bold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    StatusText(state: state, stale: context.isStale)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                // The dome, not a battery symbol, so it isn't mistaken for the phone's battery.
                DomeIcon(isLow: state.isLow, onCharge: state.onCharge)
                    .frame(width: 18, height: 18)
            } compactTrailing: {
                LevelText(state: state)
            } minimal: {
                DomeIcon(isLow: state.isLow, onCharge: state.onCharge)
                    .frame(width: 18, height: 18)
            }
        }
    }
}

private struct LevelText: View {
    let state: ConnectionActivityAttributes.ContentState
    var body: some View {
        Text(state.level.map { "\($0)%" } ?? "–")
            .foregroundStyle(WidgetPalette.levelColor(isLow: state.isLow, onCharge: state.onCharge))
            .monospacedDigit()
    }
}

private struct StatusText: View {
    let state: ConnectionActivityAttributes.ContentState
    let stale: Bool
    var body: some View {
        if !state.connected || stale {
            Text("Not connected · last seen \(state.updatedAt, style: .time)")
        } else if state.onCharge {
            Text("Connected · charging")
        } else {
            Text("Connected")
        }
    }
}

private struct LockScreenView: View {
    let name: String
    let state: ConnectionActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        HStack(spacing: 14) {
            DomeIcon(isLow: state.isLow, onCharge: state.onCharge)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                StatusText(state: state, stale: stale)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            LevelText(state: state)
                .font(.system(size: 34, weight: .bold, design: .rounded))
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }
}
