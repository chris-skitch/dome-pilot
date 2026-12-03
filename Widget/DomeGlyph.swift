import SwiftUI

/// A small, generic dome: a half-circle with a viewing panel and a lens, over a band.
/// Drawn in code so it stays crisp at Dynamic Island sizes and takes any colour.
struct DomeGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let x = rect.minX, y = rect.minY
        let baseY = y + h * 0.64
        var path = Path()

        // Dome.
        path.move(to: CGPoint(x: x, y: baseY))
        path.addArc(center: CGPoint(x: x + w / 2, y: baseY), radius: w / 2,
                    startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.closeSubpath()

        // Band under the dome.
        path.addRoundedRect(in: CGRect(x: x + w * 0.04, y: baseY + h * 0.08,
                                       width: w * 0.92, height: h * 0.16),
                            cornerSize: CGSize(width: h * 0.04, height: h * 0.04))

        // Cut-outs (even-odd fill): a viewing panel and a round lens beside it.
        path.addRoundedRect(in: CGRect(x: x + w * 0.30, y: y + h * 0.32,
                                       width: w * 0.26, height: h * 0.16),
                            cornerSize: CGSize(width: h * 0.04, height: h * 0.04))
        path.addEllipse(in: CGRect(x: x + w * 0.62, y: y + h * 0.34,
                                   width: w * 0.12, height: w * 0.12))
        return path
    }
}

/// The dome, filled with the battery colour (white, green when charging, red when low).
struct DomeIcon: View {
    let isLow: Bool
    let onCharge: Bool

    var body: some View {
        DomeGlyph()
            .fill(WidgetPalette.levelColor(isLow: isLow, onCharge: onCharge), style: FillStyle(eoFill: true))
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack(spacing: 20) {
        DomeIcon(isLow: false, onCharge: false).frame(width: 18)
        DomeIcon(isLow: false, onCharge: true).frame(width: 18)
        DomeIcon(isLow: true, onCharge: false).frame(width: 18)
        DomeIcon(isLow: false, onCharge: false).frame(width: 60)
    }
    .padding()
    .background(.black)
}
