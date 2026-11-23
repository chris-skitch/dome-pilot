import SwiftUI
import DomeProtocol

/// Speed and gentle mode, in a popover from the speed chip.
struct DriveSpeedPanel: View {
    @Bindable var model: AppModel

    private var percent: Int { Int((model.settings.speedLimit * 100).rounded()) }
    private var gentlePercent: Int { Int((AppSettings.gentleSpeed * 100).rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Speed").font(.headline)
                Spacer()
                Text("\(percent)%")
                    .font(.headline)
                    .monospacedDigit()
                    .accessibilityHidden(true)
            }
            Slider(value: $model.settings.speedLimit, in: 0.1...1.0, step: 0.05) {
                Text("Speed")
            } minimumValueLabel: {
                Image(systemName: "tortoise.fill").accessibilityLabel(Text("Slow"))
            } maximumValueLabel: {
                Image(systemName: "hare.fill").accessibilityLabel(Text("Fast"))
            }
            .accessibilityValue(Text("\(percent) percent"))
            .accessibilityIdentifier("drive.speedSlider")

            if model.settings.gentleMode, model.settings.speedLimit > AppSettings.gentleSpeed {
                Text("Gentle mode keeps it at \(gentlePercent)% or slower.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle(isOn: $model.settings.gentleMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gentle mode").font(.headline)
                    Text("Slower, and asks before your model moves by itself")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Theme.cobalt)
            .accessibilityIdentifier("drive.gentleToggle")
        }
        .padding(20)
        .frame(width: 320)
    }
}

/// A gentle pulsing ring around the stop button while something moves the model by itself.
struct DrivePulseRing: View {
    @State private var expanded = false

    var body: some View {
        Capsule()
            .stroke(Theme.stopRed, lineWidth: 3)
            .scaleEffect(expanded ? 1.18 : 1)
            .opacity(expanded ? 0 : 0.9)
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { expanded = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A round 56 pt icon button for the camera tools.
struct DriveRoundButton: View {
    let symbol: String
    let label: Text
    let id: String
    var enabled = true
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: Theme.minimumTarget, height: Theme.minimumTarget)
                .background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.ultraThinMaterial), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// One of the one-tap favourites under the picture.
struct DriveQuickButton: View {
    let symbol: String
    let title: Text
    let detail: String?
    let id: String
    var enabled = true
    let action: () -> Void

    /// Lit briefly after a tap, so the press is visible even with the sound off.
    @State private var flashed = false
    @State private var flashEnd: Task<Void, Never>?

    var body: some View {
        Button {
            action()
            withAnimation(.easeOut(duration: 0.1)) { flashed = true }
            flashEnd?.cancel()
            flashEnd = Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.3)) { flashed = false }
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: Theme.minimumTarget, height: Theme.minimumTarget)
                    .background(flashed ? AnyShapeStyle(Theme.cobalt) : AnyShapeStyle(.ultraThinMaterial),
                                in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(flashed ? 0.9 : 0.35), lineWidth: flashed ? 2 : 1))
                    .scaleEffect(flashed ? 1.12 : 1)
                title
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 70)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(detail.map { Text($0) } ?? Text(""))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }
}

/// A banner line under the status: why the model stopped, a problem, low battery.
struct DriveBanner: View {
    enum Style { case stop, warning }

    let symbol: String
    let text: Text
    let style: Style
    let id: String
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(style == .stop ? Theme.stopRed : Theme.amber)
                .accessibilityHidden(true)
            text
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Dismiss"))
                .accessibilityIdentifier("\(id).dismiss")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, onDismiss == nil ? 14 : 2)
        .padding(.vertical, onDismiss == nil ? 10 : 0)
        .frame(minHeight: 44)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(style == .stop ? Theme.stopRed.opacity(0.6) : Theme.amber.opacity(0.6), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// Red dot and elapsed time while a video is being recorded.
struct DriveRecordingBadge: View {
    let started: Date

    var body: some View {
        TimelineView(.periodic(from: started, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(started)))
            HStack(spacing: 8) {
                Circle().fill(Theme.stopRed).frame(width: 10, height: 10)
                Text("Recording \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.stopRed, lineWidth: 1.5))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("drive.recordingBadge")
    }
}

/// Applies `-driveScenario` once per launch (simulated mode only).
@MainActor
enum DriveScenarioRunner {
    private static var applied = false

    static func applyOnce(_ scenario: DriveScenario?, model: AppModel, connection: UnitConnection,
                          battery: Binding<DriveLowBatteryWatch>) {
        guard let scenario, !applied, let unit = model.simulatedUnit else { return }
        applied = true
        model.settings.hasSeenDrivingTips = true
        Task {
            while !connection.isConnected { try? await Task.sleep(for: .milliseconds(200)) }
            switch scenario {
            case .reconnecting:
                await unit.inject(.refuseConnections)
                await unit.inject(.dropControl)
            case .unauthorized:
                await unit.inject(.unauthorized)
                await unit.inject(.dropControl)
            case .cameraInUse:
                await unit.inject(.videoInUse)
                connection.retryCamera()
            case .cameraFroze:
                try? await Task.sleep(for: .seconds(2))
                await unit.inject(.stallVideo)
            case .cameraOff:
                model.settings.showCamera = false
            case .lowBattery:
                battery.wrappedValue.forced = true
                battery.wrappedValue.visible = true
            case .busy:
                // Simulated model only: shows the prominent stop button while an action runs.
                await connection.run(.patrol)
            case .noTips:
                break
            }
        }
    }
}
