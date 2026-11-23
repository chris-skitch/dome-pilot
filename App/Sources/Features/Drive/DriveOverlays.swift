import SwiftUI
import DomeSession

// MARK: - Not connected

/// Covers the controls while the app is not talking to the model, and says why in plain words.
struct DriveConnectionOverlay: View {
    let state: ConnectionState
    let name: String
    /// The saved model's id, so attempts are counted across "Try again" (which replaces
    /// the connection and this view).
    let unitID: String
    let onPairAgain: () -> Void
    let onTryAgain: () -> Void
    let onChooseAnother: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// Ticks once a second, for the "taking longer" title and the stronger next step.
    @State private var now = Date()
    private var retry: DriveRetryTracker { DriveRetryTracker.shared }

    /// Still not connected after this long: the title says so (it keeps trying).
    static let slowAfter: TimeInterval = 20

    private var elapsed: TimeInterval {
        retry.troubleSince.map { now.timeIntervalSince($0) } ?? 0
    }

    private var slow: Bool {
        (phase == .connecting || phase == .reconnecting) && elapsed >= Self.slowAfter
    }

    /// Long enough that switching the model off and on is the next thing to try.
    private var stuck: Bool {
        phase != .unauthorized && elapsed >= DriveRetryTracker.stuckAfter
    }

    private var compact: Bool { verticalSizeClass == .compact }

    private enum Phase: Hashable { case connecting, reconnecting, unauthorized, failed }

    /// The state without the attempt count, so the "taking longer" timer runs across attempts.
    private var phase: Phase {
        switch state {
        case .reconnecting: .reconnecting
        case .unauthorized: .unauthorized
        case .failed: .failed
        default: .connecting
        }
    }

    var body: some View {
        ZStack {
            // Dark enough that the controls behind cannot be half read.
            Color.black.opacity(0.85)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {}
            ScrollView {
                card
                    .padding(compact ? 8 : 24)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.connectionOverlay")
        .onAppear { retry.noteTrouble(unit: unitID) }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var card: some View {
        VStack(spacing: compact ? 8 : 14) {
            if compact {
                HStack(spacing: 10) {
                    header
                    Text(title).font(.headline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("drive.connectionTitle")
            } else {
                header
                Text(title)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("drive.connectionTitle")
            }
            Text(message)
                .font(compact ? .subheadline : .body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("drive.connectionMessage")
            if let note {
                Text(note)
                    .font(compact ? .caption : .subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if retry.attempts > 0, phase != .unauthorized {
                Text(retry.attempts == 1 ? String(localized: "Tried once")
                                         : String(localized: "Tried \(retry.attempts) times"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("drive.retryCount")
            }
            buttons
        }
        .padding(compact ? 16 : 24)
        .frame(maxWidth: compact ? 460 : 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder private var header: some View {
        switch state {
        case .unauthorized:
            Image(systemName: "lock.fill").font(compact ? .title2 : .largeTitle).foregroundStyle(Theme.amber)
        case .failed:
            Image(systemName: "wifi.exclamationmark").font(compact ? .title2 : .largeTitle).foregroundStyle(Theme.stopRed)
        default:
            ProgressView().controlSize(compact ? .regular : .large)
        }
    }

    private var buttons: some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return layout { buttonList }
    }

    @ViewBuilder private var buttonList: some View {
        switch phase {
        case .unauthorized:
            Button("Pair again", action: onPairAgain)
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("drive.pairAgain")
        case .failed, .reconnecting:
            retryButtons
        case .connecting:
            // A first connection gets the same way out once it is taking a while, and the
            // connection a "Try again" just made keeps showing that it is trying.
            if slow || retry.attempts > 0 { retryButtons }
        }
    }

    @ViewBuilder private var retryButtons: some View {
        // Busy for at least a moment after a tap, and while the new attempt is connecting.
        let trying = retry.busy || (phase == .connecting && retry.attempts > 0 && !slow)
        Button(action: onTryAgain) {
            HStack(spacing: 10) {
                if trying { ProgressView().tint(.white) }
                Text(trying ? "Trying again…" : "Try again")
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(trying)
        .accessibilityIdentifier("drive.tryAgain")
        Button("Back to my models", action: onChooseAnother)
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("drive.chooseAnother")
    }

    private var title: String {
        switch phase {
        case .reconnecting where slow, .connecting where slow:
            String(localized: "This is taking longer than usual. Still trying to reach \(name)…")
        case .reconnecting: String(localized: "Reconnecting to \(name)…")
        case .unauthorized: String(localized: "\(name) doesn't recognise this \(DriveText.deviceWord) any more")
        case .failed: String(localized: "Can't reach \(name)")
        case .connecting: String(localized: "Connecting to \(name)…")
        }
    }

    /// One plain line: what to check.
    private var message: String {
        switch phase {
        case .unauthorized:
            String(localized: "This happens if your model was reset or this \(DriveText.deviceWord) was removed from its list. Pair again to carry on — it takes a minute.")
        default:
            stuck
                ? String(localized: "Still can't find it. Switch your model off, wait 10 seconds, switch it on, then tap Try again.")
                : String(localized: "Check your model is switched on and near your Wi-Fi.")
        }
    }

    /// A smaller second line, where there is more to say.
    private var note: String? {
        switch phase {
        case .reconnecting:
            String(localized: "Your model has been stopped. When it's back, let go of the controls and press again to drive.")
        case .failed:
            String(localized: "This \(DriveText.deviceWord) needs to be on the same Wi-Fi as your model.")
        default:
            nil
        }
    }
}

// MARK: - First-time tips

enum DriveCoachTarget: Hashable {
    case joystick, dome, stop
    /// Not explained by a tip; marked so the tip bubbles keep clear of it.
    case quickRow
}

struct DriveCoachAnchorKey: PreferenceKey {
    static var defaultValue: [DriveCoachTarget: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [DriveCoachTarget: Anchor<CGRect>],
                       nextValue: () -> [DriveCoachTarget: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks a control so the first-time tips can point at it.
    func driveCoachTarget(_ target: DriveCoachTarget) -> some View {
        anchorPreference(key: DriveCoachAnchorKey.self, value: .bounds) { [target: $0] }
    }
}

/// Three short, skippable steps pointing at the joystick, the dome control and the stop button.
struct DriveCoachOverlay: View {
    let anchors: [DriveCoachTarget: Anchor<CGRect>]
    /// Space at the bottom the card must stay clear of (the simulated model's panel).
    var bottomReserve: CGFloat = 0
    @Binding var step: Int
    let onFinish: () -> Void

    private struct Step {
        let target: DriveCoachTarget
        let title: String
        let text: String
    }

    private var steps: [Step] {
        [
            Step(target: .joystick, title: String(localized: "Drive"),
                 text: String(localized: "Put your thumb on the circle and slide it the way you want to go. Let go and your model stops.")),
            Step(target: .dome, title: String(localized: "Turn the dome"),
                 text: String(localized: "Hold an arrow to turn your model's dome. Let go to stop it.")),
            Step(target: .stop, title: String(localized: "Stop"),
                 text: String(localized: "Tap Stop at any time and everything stops straight away.")),
        ]
    }

    var body: some View {
        // Laid out in the safe area (so the card never goes under the tab bar); only the
        // dimming reaches the screen edges, with its cut-out converted to its own space.
        GeometryReader { proxy in
            let current = steps[min(step, steps.count - 1)]
            let rect = anchors[current.target].map { proxy[$0] }
            let origin = proxy.frame(in: .global).origin
            let area = CGSize(width: proxy.size.width, height: proxy.size.height - bottomReserve)
            // Every marked control: the bubble keeps clear of them where there is room.
            let controls = anchors.values.map { proxy[$0] }
            ZStack(alignment: .topLeading) {
                DriveCoachDimming(cutout: rect?.offsetBy(dx: origin.x, dy: origin.y))
                if let rect {
                    highlight(rect)
                    callout(current, near: rect, avoiding: controls, in: area)
                } else {
                    callout(current, near: CGRect(x: area.width / 2, y: area.height / 2, width: 0, height: 0),
                            avoiding: [], in: area)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drive.coach")
    }

    private func highlight(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) / 2 + 10, style: .continuous)
            .strokeBorder(Theme.amber, lineWidth: 3)
            .frame(width: rect.width + 20, height: rect.height + 20)
            .position(x: rect.midX, y: rect.midY)
            .accessibilityHidden(true)
    }

    private func callout(_ current: Step, near rect: CGRect, avoiding controls: [CGRect],
                         in size: CGSize) -> some View {
        let width = min(320, size.width - 32)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Tip \(step + 1) of \(steps.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(current.title)
                .font(.title3.bold())
            Text(current.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Skip tips", action: onFinish)
                    .accessibilityIdentifier("drive.coach.skip")
                Spacer()
                Button(step == steps.count - 1 ? "Start driving" : "Next") {
                    if step >= steps.count - 1 { onFinish() } else { step += 1 }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.cobalt)
                .accessibilityIdentifier("drive.coach.next")
            }
            .font(.headline)
            .frame(minHeight: 44)
        }
        .padding(18)
        .frame(width: width, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.top) { d in
            -Self.origin(for: d.height, width: width, near: rect, avoiding: controls, in: size).y
        }
        .alignmentGuide(.leading) { d in
            -Self.origin(for: d.height, width: width, near: rect, avoiding: controls, in: size).x
        }
    }

    /// The first place that fits on screen and covers neither the target nor any other marked
    /// control: below or above the target, beside it, or above all the bottom controls (in
    /// portrait, above the lower panel). Where nothing is clear: below the target if it fits,
    /// else above, else beside it (landscape, where height is short).
    nonisolated static func origin(for height: CGFloat, width: CGFloat, near rect: CGRect,
                                   avoiding controls: [CGRect], in size: CGSize) -> CGPoint {
        let gap: CGFloat = 18
        let top: CGFloat = 8, bottom = size.height - 8
        let left: CGFloat = 8, right = size.width - 8
        let centredX = min(max(rect.midX - width / 2, left), right - width)
        let clampedY = min(max(rect.midY - height / 2, top), bottom - height)
        // The highlight ring is drawn 10 pt outside the control.
        let keepClear = (controls + [rect]).map { $0.insetBy(dx: -12, dy: -12) }
        let lowControls = controls.filter { $0.midY > size.height / 2 } + [rect]
        let panelTop = lowControls.map(\.minY).min() ?? rect.minY
        let candidates = [
            CGPoint(x: centredX, y: rect.maxY + gap),
            CGPoint(x: centredX, y: rect.minY - gap - height),
            CGPoint(x: rect.maxX + gap, y: clampedY),
            CGPoint(x: rect.minX - gap - width, y: clampedY),
            CGPoint(x: centredX, y: panelTop - gap - height),
            CGPoint(x: (size.width - width) / 2, y: panelTop - gap - height),
        ]
        for point in candidates {
            let frame = CGRect(origin: point, size: CGSize(width: width, height: height))
            guard frame.minX >= left, frame.maxX <= right, frame.minY >= top, frame.maxY <= bottom else { continue }
            if !keepClear.contains(where: { $0.intersects(frame) }) { return point }
        }
        if bottom - rect.maxY - gap >= height { return CGPoint(x: centredX, y: rect.maxY + gap) }
        if rect.minY - gap - top >= height { return CGPoint(x: centredX, y: rect.minY - gap - height) }
        if bottom - rect.maxY - gap >= height { return CGPoint(x: centredX, y: rect.maxY + gap) }
        if rect.minY - gap - top >= height { return CGPoint(x: centredX, y: rect.minY - gap - height) }
        let y = min(max(rect.midY - height / 2, top), bottom - height)
        if right - rect.maxX - gap >= width { return CGPoint(x: rect.maxX + gap, y: y) }
        return CGPoint(x: max(left, rect.minX - gap - width), y: y)
    }
}

/// The dark layer behind the tips, edge to edge, with a hole over the control being explained.
private struct DriveCoachDimming: View {
    /// In global coordinates.
    let cutout: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            Rectangle()
                .fill(.black.opacity(0.62))
                .mask {
                    ZStack {
                        Rectangle()
                        if let cutout {
                            RoundedRectangle(cornerRadius: min(cutout.width, cutout.height) / 2 + 10, style: .continuous)
                                .frame(width: cutout.width + 20, height: cutout.height + 20)
                                .position(x: cutout.midX - origin.x, y: cutout.midY - origin.y)
                                .blendMode(.destinationOut)
                        }
                    }
                    .compositingGroup()
                }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityHidden(true)
    }
}
