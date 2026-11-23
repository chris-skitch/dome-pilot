import SwiftUI

/// The model's two status lights, both big circles on the dome: one on the front, one on
/// the back. Every instruction says which one, in words and in the picture.
enum SetupLight: Equatable {
    case blue, purple, yellow, green, off

    enum Side { case front, back }

    /// Measured on a real model: the front light shows pairing and connection (blue,
    /// purple, red); the back light shows the Wi-Fi mode (green, yellow).
    var side: Side {
        switch self {
        case .blue, .purple, .off: .front
        case .yellow, .green: .back
        }
    }

    var colour: Color {
        switch self {
        case .blue: Color(red: 0.16, green: 0.45, blue: 1.0)
        case .purple: Color(red: 0.62, green: 0.32, blue: 0.95)
        case .yellow: Color(red: 1.0, green: 0.8, blue: 0.0)
        case .green: Theme.good
        case .off: Color(uiColor: .systemGray3)
        }
    }

    /// Caption for a light that is not the one to watch but whose colour is known.
    var stays: String {
        switch self {
        case .green: String(localized: "Stays green")
        case .yellow: String(localized: "Stays yellow")
        case .purple: String(localized: "Purple")
        case .blue: String(localized: "Blue")
        case .off: ""
        }
    }

    /// The light described in words, so colour and position are never the only signal.
    func description(flashing: Bool) -> String {
        switch self {
        case .blue: flashing ? String(localized: "Front light, flashing blue slowly") : String(localized: "Front light, blue")
        case .purple: String(localized: "Front light, purple")
        case .yellow: String(localized: "Back light, yellow")
        case .green: String(localized: "Back light, green")
        case .off: String(localized: "Light off")
        }
    }
}

/// The six unlabelled buttons in a column on the front of the body.
enum SetupButtons {
    static let count = 6
    static let pair = 4
    static let mode = 5
    static let power = 6
    /// Button 1 is the top one of the column (the kit's user guide, page 4).
    static let oneAtTop = true

    /// 0 = top slot.
    static func slot(of number: Int) -> Int {
        oneAtTop ? number - 1 : count - number
    }

    /// Where a button is, in words: "third from the bottom".
    static func position(of number: Int) -> String {
        switch slot(of: number) {
        case 0: String(localized: "the top one")
        case 1: String(localized: "second from the top")
        case 2: String(localized: "third from the top")
        case 3: String(localized: "third from the bottom")
        case 4: String(localized: "second from the bottom")
        default: String(localized: "the bottom one")
        }
    }
}

/// A glowing light dot. Flashing is animated unless Reduce Motion is on, when it shows
/// a still double ring instead.
struct SetupLightDot: View {
    let light: SetupLight
    var flashing = false
    var size: CGFloat = 26

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        ZStack {
            if flashing && reduceMotion {
                Circle().stroke(light.colour.opacity(0.5), lineWidth: 2).frame(width: size * 1.9, height: size * 1.9)
                Circle().stroke(light.colour.opacity(0.8), lineWidth: 2).frame(width: size * 1.45, height: size * 1.45)
            }
            Circle()
                .fill(light.colour)
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 2))
                .shadow(color: light == .off ? .clear : light.colour.opacity(dimmed ? 0.0 : 0.9),
                        radius: dimmed ? 0 : size * 0.6)
                .opacity(dimmed ? 0.2 : 1)
        }
        .frame(width: size * 2, height: size * 2)
        .onAppear { startFlashing() }
        .onChange(of: reduceMotion) { startFlashing() }
        .accessibilityHidden(true)
    }

    private func startFlashing() {
        guard flashing, !reduceMotion else {
            dimmed = false
            return
        }
        withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
            dimmed = true
        }
    }
}

/// The top half of a circle, flat side down.
private struct SetupDomeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width / 2, rect.height)
        let centre = CGPoint(x: rect.midX, y: rect.maxY)
        path.move(to: CGPoint(x: centre.x - radius, y: centre.y))
        path.addArc(center: centre, radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// A small drawing of the model for lists and headers: a dome with its status light and
/// camera, on a plain body with the column of six buttons. Deliberately a diagram, not a
/// likeness: no legs, no panel detail, no colour scheme.
struct SetupModelGlyph: View {
    var light: SetupLight = .green
    var flashing = false
    /// Highlight the camera on the dome.
    var highlightCamera = false

    var body: some View {
        GeometryReader { geo in
            let w = min(geo.size.width, geo.size.height * 0.85)
            let domeHeight = w * 0.42
            let bodyHeight = w * 0.62
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    // Dome: camera above, status light below it.
                    ZStack {
                        SetupDomeShape()
                            .fill(LinearGradient(colors: [Color(uiColor: .systemGray4), Color(uiColor: .systemGray2)],
                                                 startPoint: .top, endPoint: .bottom))
                        Circle()
                            .fill(Color.black.opacity(0.85))
                            .frame(width: w * 0.1, height: w * 0.1)
                            .overlay {
                                if highlightCamera {
                                    Circle().stroke(Theme.amber, lineWidth: 3).frame(width: w * 0.2, height: w * 0.2)
                                }
                            }
                            .offset(y: -domeHeight * 0.18)
                        SetupLightDot(light: light, flashing: flashing, size: w * 0.1)
                            .offset(y: domeHeight * 0.26)
                    }
                    .frame(width: w * 0.8, height: domeHeight)

                    // Body with the button column.
                    ZStack {
                        RoundedRectangle(cornerRadius: w * 0.06, style: .continuous)
                            .fill(Color(uiColor: .systemGray5))
                            .overlay(RoundedRectangle(cornerRadius: w * 0.06, style: .continuous)
                                .strokeBorder(Color(uiColor: .systemGray3), lineWidth: 2))
                        HStack(spacing: w * 0.1) {
                            VStack(spacing: w * 0.022) {
                                ForEach(0..<SetupButtons.count, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 1.5).fill(Color(uiColor: .systemGray2))
                                        .frame(width: w * 0.15, height: w * 0.035)
                                }
                            }
                            VStack(spacing: w * 0.04) {
                                RoundedRectangle(cornerRadius: w * 0.03).fill(Color(uiColor: .systemGray3))
                                    .frame(width: w * 0.13, height: w * 0.14)
                                RoundedRectangle(cornerRadius: w * 0.03).fill(Color(uiColor: .systemGray3))
                                    .frame(width: w * 0.13, height: w * 0.14)
                            }
                        }
                    }
                    .frame(width: w * 0.8, height: bodyHeight)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// One side of the dome, front or back, with its status light. The light this step is
/// about is lit and ringed; on the other side it is drawn dark.
struct SetupDomeView: View {
    let side: SetupLight.Side
    /// nil = this side's light is not the one to look at.
    var light: SetupLight?
    var flashing = false
    var highlightCamera = false
    /// Ring the light: it is the one this step is about.
    var ringed = true

    var body: some View {
        GeometryReader { geo in
            let w = min(geo.size.width, geo.size.height * 1.7)
            let h = w * 0.56
            ZStack {
                SetupDomeShape()
                    .fill(LinearGradient(colors: [Color(uiColor: .systemGray5), Color(uiColor: .systemGray3)],
                                         startPoint: .top, endPoint: .bottom))
                SetupDomeShape().stroke(Color(uiColor: .systemGray2), lineWidth: 1.5)
                // The band the lights sit in.
                Rectangle().fill(Color(uiColor: .systemGray2).opacity(0.55))
                    .frame(width: w * 0.97, height: h * 0.07)
                    .offset(y: h * 0.42)
                if side == .front {
                    // Camera housing near the top.
                    RoundedRectangle(cornerRadius: w * 0.02)
                        .fill(Color(uiColor: .systemGray))
                        .frame(width: w * 0.2, height: h * 0.3)
                        .overlay(Circle().fill(Color.black.opacity(0.85)).frame(width: w * 0.1))
                        .overlay {
                            if highlightCamera {
                                Circle().stroke(Theme.amber, lineWidth: 3).frame(width: w * 0.2, height: w * 0.2)
                            }
                        }
                        .offset(y: -h * 0.2)
                    // Projector tube to the right of the light.
                    Circle().fill(Color(uiColor: .darkGray))
                        .frame(width: w * 0.085)
                        .offset(x: w * 0.23, y: h * 0.21)
                }
                if side == .back {
                    Circle().fill(Color(uiColor: .darkGray))
                        .frame(width: w * 0.1)
                        .offset(x: w * 0.2, y: h * 0.21)
                    HStack(spacing: w * 0.025) {
                        Circle().fill(Color(uiColor: .systemGray)).frame(width: w * 0.035)
                        Circle().fill(Color(uiColor: .systemGray)).frame(width: w * 0.035)
                    }
                    .offset(x: -w * 0.02, y: -h * 0.02)
                }
                statusLight(size: w * 0.13)
                    .offset(x: side == .front ? w * 0.05 : -w * 0.03, y: h * 0.21)
            }
            .frame(width: w, height: h)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func statusLight(size: CGFloat) -> some View {
        if let light, light != .off {
            SetupLightDot(light: light, flashing: flashing, size: size)
                .background(Circle().stroke(ringed ? Theme.amber : .clear, lineWidth: 2.5).frame(width: size * 1.6, height: size * 1.6))
        } else {
            Circle().fill(Color(uiColor: .systemGray4))
                .overlay(Circle().strokeBorder(Color(uiColor: .systemGray2), lineWidth: 1.5))
                .frame(width: size, height: size)
        }
    }
}

/// Front and back of the dome side by side, so it is clear which of the two lights a
/// step means. The side to look at is at full strength and labelled; the other is faded.
struct SetupDomePair: View {
    var light: SetupLight
    var flashing = false
    var highlightCamera = false
    /// The light on the other side of the dome, when the step knows what it shows
    /// (a model found on home Wi-Fi has a green back light). nil = don't guess.
    var other: SetupLight?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            tile(.front, title: String(localized: "Front of dome"))
            tile(.back, title: String(localized: "Back of dome"))
        }
        .accessibilityHidden(true)
    }

    private func tile(_ side: SetupLight.Side, title: String) -> some View {
        let active = light != .off && light.side == side
        let wanted = active || (side == .front && highlightCamera)
        let known: SetupLight? = (!active && other?.side == side && other != .off) ? other : nil
        return VStack(spacing: 6) {
            SetupDomeView(side: side, light: active ? light : known, flashing: active && flashing,
                          highlightCamera: side == .front && highlightCamera, ringed: active)
                .frame(height: 78)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(wanted ? .primary : .secondary)
            if let known {
                Text(known.stays)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                Text(active ? String(localized: "Look here") : " ")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(active ? Theme.navy : .clear, in: Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(wanted || light == .off ? 1 : (known != nil ? 0.8 : 0.45))
    }
}

/// The column of six buttons on the front of the body, numbered, with the one to press
/// highlighted. The buttons on the model have no labels.
struct SetupButtonColumn: View {
    /// nil draws the plain numbered column, for the key in Help.
    let highlight: Int?

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            // Where the column is: front of the body, left of the two vents.
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: .systemGray5))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(uiColor: .systemGray3), lineWidth: 1.5))
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 5) {
                        ForEach(0..<SetupButtons.count, id: \.self) { slot in
                            let number = SetupButtons.oneAtTop ? slot + 1 : SetupButtons.count - slot
                            let wanted = number == highlight
                            HStack(spacing: 6) {
                                Text("\(number)")
                                    .font(.system(size: 13, weight: wanted ? .heavy : .semibold, design: .rounded))
                                    .foregroundStyle(wanted ? Color.primary : Color.secondary)
                                    .frame(width: 14)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(wanted ? Theme.amber : Color(uiColor: .systemGray2))
                                    .frame(width: 46, height: 13)
                                    .overlay(RoundedRectangle(cornerRadius: 3)
                                        .strokeBorder(wanted ? Theme.navy : .clear, lineWidth: 2))
                                Image(systemName: "hand.point.left.fill")
                                    .font(.system(size: 17))
                                    .foregroundStyle(Theme.navy)
                                    .opacity(wanted ? 1 : 0)
                            }
                        }
                    }
                    VStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 7).fill(Color(uiColor: .systemGray3)).frame(width: 30, height: 40)
                        RoundedRectangle(cornerRadius: 7).fill(Color(uiColor: .systemGray3)).frame(width: 30, height: 40)
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(width: 176, height: 132)

            VStack(alignment: .leading, spacing: 4) {
                if let highlight {
                    Text("Button \(highlight)")
                        .font(.headline)
                    Text(SetupButtons.position(of: highlight))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text("Front of the body, in the column of six, left of the two vents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(highlight.map { Text("Button \($0) is \(SetupButtons.position(of: $0)) in the column of six buttons on the front of the body.") }
            ?? Text("Six buttons in a column on the front of the body, numbered 1 at the top to 6 at the bottom."))
    }
}

/// A picture for a physical step: which button to press (if any) and which of the two
/// dome lights to watch, with a caption that says the same in words.
struct SetupStepPicture: View {
    var light: SetupLight
    var flashing = false
    var button: Int?
    var highlightCamera = false
    var caption: String?
    /// What the other dome light shows during this step, when that is known.
    var other: SetupLight?

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let label = HStack(spacing: 8) {
            Circle().fill(light.colour).frame(width: 10, height: 10)
            Text(caption ?? light.description(flashing: flashing))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(caption ?? light.description(flashing: flashing)))
        let domes = SetupDomePair(light: light, flashing: flashing, highlightCamera: highlightCamera, other: other)
        Group {
            if verticalSizeClass == .compact {
                // Landscape on a phone: one row, so the instructions and button stay in view.
                HStack(spacing: 20) {
                    if let button { SetupButtonColumn(highlight: button) }
                    VStack(spacing: 6) {
                        domes.frame(maxWidth: 300)
                        label
                    }
                }
                .padding(.horizontal, 16)
            } else {
                VStack(spacing: 12) {
                    if let button {
                        SetupButtonColumn(highlight: button)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                    domes
                    label
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }
}

/// Phone and model with Wi-Fi waves between them.
struct SetupPhoneAndModelPicture: View {
    var symbol = "wifi"

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "iphone")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Theme.cobalt)
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Theme.cobalt.opacity(0.7))
            SetupModelGlyph(light: .green)
                .frame(width: 90, height: 100)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Pulsing circles behind a Wi-Fi symbol while searching.
struct SetupSearchingPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { ring in
                Circle()
                    .stroke(Theme.cobalt.opacity(0.35), lineWidth: 2)
                    .scaleEffect(reduceMotion ? 0.5 + Double(ring) * 0.25 : (expanded ? 1 : 0.3))
                    .opacity(reduceMotion ? 0.8 - Double(ring) * 0.2 : (expanded ? 0 : 0.9))
                    .animation(reduceMotion ? nil :
                        .easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(ring) * 0.8),
                        value: expanded)
            }
            Circle()
                .fill(Theme.cobalt)
                .frame(width: 64, height: 64)
            Image(systemName: "wifi")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 150, height: 150)
        .onAppear { expanded = true }
        .accessibilityHidden(true)
    }
}

/// How to switch the model on: the main switch underneath, then the power button if the
/// dome lights are still off. Shown while looking for a model.
struct SetupSwitchOnCard: View {
    var body: some View {
        SetupCard {
            Text("Is your model switched on?").font(.headline)
            SetupNumberedStep(number: 1, text: String(localized: "Flip the main power switch. It is underneath, on the right-hand side as your model faces you."))
            SetupNumberedStep(number: 2, text: String(localized: "If both lights on the dome are still off, press button \(SetupButtons.power) briefly: \(SetupButtons.position(of: SetupButtons.power)) in the column of six."))
            SetupButtonColumn(highlight: SetupButtons.power)
            SetupNumberedStep(number: 3, text: String(localized: "Wait until the front light is purple and your model makes a sound. That takes a few seconds."))
        }
        .accessibilityIdentifier("onboarding.switchOn")
    }
}
