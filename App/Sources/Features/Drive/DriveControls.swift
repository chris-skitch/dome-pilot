import SwiftUI
import UIKit

// MARK: - Touch tracking

/// Follows one finger for as long as it is down and always reports the end, including when
/// the system cancels the touch (Control Centre, a call, a notification). SwiftUI's
/// `DragGesture.onEnded` is not called on cancellation, so the driving controls use this.
final class DriveTouchView: UIView {
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    var acceptsTouches = true

    private weak var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Stops following the finger that is down without reporting an end. That finger is then
    /// ignored until it lifts, so a held control never resumes after a stop: the person lets
    /// go and presses again.
    func forget() {
        activeTouch = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard acceptsTouches, activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        onBegan?(touch.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        guard acceptsTouches else {
            forget()
            return
        }
        onMoved?(touch.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        onEnded?()
    }
}

/// SwiftUI wrapper for `DriveTouchView`. Changing `resetToken` (or disabling it) makes it
/// forget the finger that is down.
struct DriveTouchSurface: UIViewRepresentable {
    var isEnabled: Bool
    var resetToken: Int
    var onBegan: (CGPoint) -> Void
    var onMoved: (CGPoint) -> Void
    var onEnded: () -> Void

    final class Coordinator {
        var lastToken = 0
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.lastToken = resetToken
        return coordinator
    }

    func makeUIView(context: Context) -> DriveTouchView {
        DriveTouchView(frame: .zero)
    }

    func updateUIView(_ view: DriveTouchView, context: Context) {
        view.onBegan = onBegan
        view.onMoved = onMoved
        view.onEnded = onEnded
        view.acceptsTouches = isEnabled
        if !isEnabled { view.forget() }
        if context.coordinator.lastToken != resetToken {
            context.coordinator.lastToken = resetToken
            view.forget()
        }
    }
}

// MARK: - Joystick

/// The drive stick: put a thumb anywhere on it and slide. Analogue in every direction,
/// forward is up, springs back when the finger lifts.
struct DriveJoystick: View {
    let diameter: CGFloat
    let isEnabled: Bool
    let resetToken: Int
    let haptics: Bool
    /// x right, y forward, both -1…1. (0, 0) means released.
    let onChange: (Double, Double) -> Void

    @State private var knob: CGSize = .zero
    @State private var start: CGPoint?
    @State private var awayFromCentre = false

    private var knobDiameter: CGFloat { diameter * 0.42 }
    private var travel: CGFloat { (diameter - knobDiameter) / 2 }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().strokeBorder(.white.opacity(0.55), lineWidth: 2))
                    .overlay(guides)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                Circle()
                    .fill(Theme.cobalt.gradient)
                    .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: 3))
                    .frame(width: knobDiameter, height: knobDiameter)
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 3)
                    .offset(knob)
                    .animation(start == nil ? .spring(response: 0.25, dampingFraction: 0.6) : nil, value: knob)
                DriveTouchSurface(isEnabled: isEnabled, resetToken: resetToken,
                                  onBegan: began, onMoved: moved, onEnded: ended)
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Drive"))
            .accessibilityHint(Text("Slide your finger the way you want your model to go. Let go to stop."))
            .accessibilityValue(Text(directionText))
            .accessibilityAddTraits(.allowsDirectInteraction)
            .disabled(!isEnabled)
            .accessibilityIdentifier("drive.joystick")

            Text("Drive")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 2)
                .accessibilityHidden(true)
        }
        .opacity(isEnabled ? 1 : 0.4)
        .onChange(of: resetToken) { snapBack() }
        .onChange(of: isEnabled) { _, enabled in if !enabled { snapBack() } }
    }

    private var guides: some View {
        let r = diameter / 2 - diameter * 0.1
        return ZStack {
            chevron("chevron.up").offset(y: -r)
            chevron("chevron.down").offset(y: r)
            chevron("chevron.left").offset(x: -r)
            chevron("chevron.right").offset(x: r)
        }
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: diameter * 0.09, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .shadow(color: .black.opacity(0.5), radius: 1)
    }

    private var directionText: String {
        let m = hypot(knob.width, knob.height) / max(travel, 1)
        guard m > 0.15 else { return String(localized: "Not moving") }
        let angle = atan2(knob.width, -knob.height) * 180 / .pi
        switch angle {
        case -22.5..<22.5: return String(localized: "Forward")
        case 22.5..<67.5: return String(localized: "Forward right")
        case 67.5..<112.5: return String(localized: "Right")
        case 112.5..<157.5: return String(localized: "Back right")
        case -67.5 ..< -22.5: return String(localized: "Forward left")
        case -112.5 ..< -67.5: return String(localized: "Left")
        case -157.5 ..< -112.5: return String(localized: "Back left")
        default: return String(localized: "Back")
        }
    }

    private func began(_ point: CGPoint) {
        start = point
    }

    private func moved(_ point: CGPoint) {
        guard let start else { return }
        var dx = point.x - start.x
        var dy = point.y - start.y
        let length = hypot(dx, dy)
        if length > travel {
            dx *= travel / length
            dy *= travel / length
        }
        knob = CGSize(width: dx, height: dy)
        let x = Double(dx / travel)
        let y = Double(-dy / travel)
        let away = hypot(x, y) > 0.15
        if away != awayFromCentre {
            awayFromCentre = away
            DriveHaptics.tick(haptics)
        }
        onChange(x, y)
    }

    private func ended() {
        onChange(0, 0)
        snapBack()
    }

    private func snapBack() {
        if awayFromCentre { DriveHaptics.tick(haptics) }
        awayFromCentre = false
        start = nil
        knob = .zero
    }
}

// MARK: - Dome

/// Two big hold-to-turn buttons for the dome. Holding both: the one pressed last wins;
/// releasing it falls back to the other only while that one is still held.
struct DriveDomeControl: View {
    let buttonSize: CGFloat
    let isEnabled: Bool
    let resetToken: Int
    let haptics: Bool
    /// -1 left, 0 released, 1 right.
    let onChange: (Int) -> Void

    @State private var held: [Int] = []

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                holdButton(direction: -1, symbol: "arrow.counterclockwise",
                           label: Text("Turn dome left"), id: "drive.domeLeft")
                holdButton(direction: 1, symbol: "arrow.clockwise",
                           label: Text("Turn dome right"), id: "drive.domeRight")
            }
            Text("Dome · hold to turn")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 2)
                .accessibilityHidden(true)
        }
        .opacity(isEnabled ? 1 : 0.4)
        .onChange(of: resetToken) { held = [] }
        .onChange(of: isEnabled) { _, enabled in if !enabled { held = [] } }
    }

    private func holdButton(direction: Int, symbol: String, label: Text, id: String) -> some View {
        let isHeld = held.last == direction
        return ZStack {
            RoundedRectangle(cornerRadius: buttonSize * 0.3, style: .continuous)
                .fill(isHeld ? AnyShapeStyle(Theme.cobalt) : AnyShapeStyle(.ultraThinMaterial))
                .overlay(RoundedRectangle(cornerRadius: buttonSize * 0.3, style: .continuous)
                    .strokeBorder(.white.opacity(0.55), lineWidth: 2))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            Image(systemName: symbol)
                .font(.system(size: buttonSize * 0.38, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(isHeld ? 0 : 0.5), radius: 2)
            DriveTouchSurface(
                isEnabled: isEnabled, resetToken: resetToken,
                onBegan: { _ in press(direction) },
                onMoved: { _ in },
                onEnded: { lift(direction) })
        }
        .frame(width: buttonSize, height: buttonSize)
        .scaleEffect(isHeld ? 0.94 : 1)
        .animation(.easeOut(duration: 0.1), value: isHeld)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(Text("Hold to turn. Let go to stop."))
        .accessibilityAddTraits([.isButton, .allowsDirectInteraction])
        .accessibilityValue(isHeld ? Text("Turning") : Text(""))
        .disabled(!isEnabled)
        .accessibilityIdentifier(id)
    }

    private func press(_ direction: Int) {
        held.removeAll { $0 == direction }
        held.append(direction)
        DriveHaptics.tick(haptics)
        onChange(direction)
    }

    private func lift(_ direction: Int) {
        let wasCurrent = held.last == direction
        held.removeAll { $0 == direction }
        guard wasCurrent else { return }
        onChange(held.last ?? 0)
    }
}
