import Foundation
import DomeProtocol
import CoreGraphics
import ImageIO

/// Where the simulated unit "is" and which way its dome faces. Drives the test card.
public struct DemoPose: Sendable, Equatable {
    /// Dome heading in degrees, -180 ..< 180. Increases while the dome turns right (`head-dir` 1).
    public var domeDegrees: Double = 0
    /// Distance driven forwards, in arbitrary units (about 1 per second at full power).
    public var forward: Double = 0
    /// Distance driven to the right.
    public var lateral: Double = 0

    public init(domeDegrees: Double = 0, forward: Double = 0, lateral: Double = 0) {
        self.domeDegrees = domeDegrees
        self.forward = forward
        self.lateral = lateral
    }
}

/// Draws the original test card the demo camera streams: a sky, a ground with perspective
/// stripes, a ring of simple geometric landmarks and a seven-segment frame counter.
/// The picture pans as the dome turns and the ground scrolls and the landmarks swell as
/// the unit drives. No text, no outside imagery.
public enum DemoCamera {
    /// The picture as the person sees it (after rotating the received image 90 degrees clockwise).
    public static let uprightWidth = 480
    public static let uprightHeight = 360
    /// The JPEG as transmitted: the upright picture rotated 90 degrees counter-clockwise.
    public static let transmittedWidth = uprightHeight
    public static let transmittedHeight = uprightWidth

    /// The frame counter helps tests tell frames apart. The app turns it off so the
    /// demo picture has no unexplained numbers in the corner.
    public static let showsFrameCounter = LatestValue<Bool>(true)

    private static let pixelsPerDegree = 8.0
    private static let horizon = 190.0

    /// A JPEG of the test card, pre-rotated the way the unit sends it.
    public static func jpeg(pose: DemoPose, frame: Int) -> Data? {
        guard let ctx = CGContext(
            data: nil, width: transmittedWidth, height: transmittedHeight,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        // Upright point (x right, y up) -> transmitted point (360 - y, x): a quarter turn
        // counter-clockwise, so that rotating the received image clockwise restores it.
        ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(transmittedWidth), ty: 0))
        drawUpright(in: ctx, pose: pose, frame: frame)
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    // MARK: Drawing (upright coordinates, origin bottom-left)

    private static func color(_ r: Double, _ g: Double, _ b: Double) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: 1)
    }

    private static func wrapDegrees(_ d: Double) -> Double {
        var x = d.truncatingRemainder(dividingBy: 360)
        if x >= 180 { x -= 360 }
        if x < -180 { x += 360 }
        return x
    }

    private static func triangleWave(_ x: Double) -> Double {
        let f = x - x.rounded(.down)
        return f < 0.5 ? f * 2 : 2 - f * 2
    }

    private static func drawUpright(in ctx: CGContext, pose: DemoPose, frame: Int) {
        let w = Double(uprightWidth), h = Double(uprightHeight)
        let cx = w / 2

        // Sky.
        let space = CGColorSpaceCreateDeviceRGB()
        if let gradient = CGGradient(colorsSpace: space, colors: [color(0.80, 0.90, 0.99), color(0.30, 0.52, 0.90)] as CFArray, locations: [0, 1]) {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: horizon, width: w, height: h - horizon))
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: h), options: [])
            ctx.restoreGState()
        }

        // Ground: perspective bands that approach as the unit drives forwards.
        ctx.setFillColor(color(0.42, 0.33, 0.22))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: horizon))
        let scroll = pose.forward * 2
        let whole = Int(scroll.rounded(.down))
        let phase = scroll - Double(whole)
        let bandCount = 16
        for k in 1...bandCount {
            let near = 160 / (Double(k) - phase + 0.0001)
            let far = 160 / (Double(k + 1) - phase)
            guard (k + whole) % 2 == 0 else { continue }
            let top = horizon - min(far, horizon)
            let bottom = horizon - min(near, horizon)
            if top > bottom {
                ctx.setFillColor(color(0.50, 0.40, 0.27))
                ctx.fill(CGRect(x: 0, y: bottom, width: w, height: top - bottom))
            }
        }
        // Converging lines every 15 degrees of bearing: they slide sideways as the dome turns.
        ctx.setStrokeColor(color(0.32, 0.25, 0.17))
        ctx.setLineWidth(2)
        for j in -12..<12 {
            let bearing = wrapDegrees(Double(j) * 15 - pose.domeDegrees - pose.lateral * 6)
            let x = cx + bearing * pixelsPerDegree
            guard abs(x - cx) < w else { continue }
            ctx.move(to: CGPoint(x: x, y: horizon))
            ctx.addLine(to: CGPoint(x: cx + (x - cx) * 3.2, y: 0))
        }
        ctx.strokePath()
        // Horizon line.
        ctx.setFillColor(color(0.20, 0.30, 0.20))
        ctx.fill(CGRect(x: 0, y: horizon - 2, width: w, height: 3))

        // Landmarks on fixed bearings; they swell and shrink with distance driven.
        let zoom = 1 + 0.35 * triangleWave(pose.forward / 8)
        struct Landmark { let bearing: Double; let kind: Int; let size: Double; let rgb: (Double, Double, Double) }
        let landmarks = [
            Landmark(bearing: 0, kind: 0, size: 70, rgb: (0.85, 0.25, 0.20)),
            Landmark(bearing: 38, kind: 1, size: 60, rgb: (0.98, 0.82, 0.20)),
            Landmark(bearing: -45, kind: 2, size: 50, rgb: (0.96, 0.96, 0.96)),
            Landmark(bearing: 95, kind: 3, size: 64, rgb: (0.30, 0.70, 0.40)),
            Landmark(bearing: -100, kind: 1, size: 80, rgb: (0.70, 0.40, 0.85)),
            Landmark(bearing: 150, kind: 0, size: 90, rgb: (0.20, 0.55, 0.80)),
            Landmark(bearing: -160, kind: 2, size: 70, rgb: (0.95, 0.60, 0.20)),
        ]
        for l in landmarks {
            let bearing = wrapDegrees(l.bearing - pose.domeDegrees - pose.lateral * 6)
            let x = cx + bearing * pixelsPerDegree
            guard abs(x - cx) < w / 2 + 80 else { continue }
            let s = l.size * zoom
            ctx.setFillColor(color(l.rgb.0, l.rgb.1, l.rgb.2))
            switch l.kind {
            case 0: ctx.fill(CGRect(x: x - s * 0.18, y: horizon, width: s * 0.36, height: s * 1.3))
            case 1:
                ctx.move(to: CGPoint(x: x - s * 0.5, y: horizon))
                ctx.addLine(to: CGPoint(x: x + s * 0.5, y: horizon))
                ctx.addLine(to: CGPoint(x: x, y: horizon + s))
                ctx.fillPath()
            case 2: ctx.fillEllipse(in: CGRect(x: x - s * 0.4, y: horizon + s * 0.1, width: s * 0.8, height: s * 0.8))
            default:
                ctx.fill(CGRect(x: x - s * 0.55, y: horizon, width: s * 0.3, height: s * 0.9))
                ctx.fill(CGRect(x: x + s * 0.25, y: horizon, width: s * 0.3, height: s * 0.9))
            }
        }

        // Fixed centre mark, so a pan is easy to see against the scene.
        ctx.setFillColor(color(1, 1, 1))
        ctx.fill(CGRect(x: cx - 1, y: horizon + 6, width: 2, height: 16))
        ctx.fill(CGRect(x: cx - 8, y: horizon + 13, width: 16, height: 2))

        if showsFrameCounter.get() { drawCounter(in: ctx, value: frame, originX: 12, originY: h - 36) }
    }

    // MARK: Seven-segment counter

    /// Segments a-g for digits 0-9.
    private static let segmentMasks: [UInt8] = [
        0b0111111, 0b0000110, 0b1011011, 0b1001111, 0b1100110,
        0b1101101, 0b1111101, 0b0000111, 0b1111111, 0b1101111,
    ]

    private static func drawCounter(in ctx: CGContext, value: Int, originX: Double, originY: Double) {
        let digits = 4
        let digitWidth = 16.0, digitHeight = 28.0, thickness = 3.0, gap = 6.0
        ctx.setFillColor(color(0, 0, 0))
        ctx.fill(CGRect(x: originX - 4, y: originY - 4, width: Double(digits) * (digitWidth + gap) + 2, height: digitHeight + 8))
        ctx.setFillColor(color(1, 0.9, 0.2))
        var remaining = abs(value) % 10_000
        for i in (0..<digits).reversed() {
            let d = remaining % 10
            remaining /= 10
            let x = originX + Double(i) * (digitWidth + gap)
            let mask = segmentMasks[d]
            let half = digitHeight / 2
            let rects: [CGRect] = [
                CGRect(x: x, y: originY + digitHeight - thickness, width: digitWidth, height: thickness),   // a top
                CGRect(x: x + digitWidth - thickness, y: originY + half, width: thickness, height: half),     // b upper right
                CGRect(x: x + digitWidth - thickness, y: originY, width: thickness, height: half),            // c lower right
                CGRect(x: x, y: originY, width: digitWidth, height: thickness),                               // d bottom
                CGRect(x: x, y: originY, width: thickness, height: half),                                     // e lower left
                CGRect(x: x, y: originY + half, width: thickness, height: half),                              // f upper left
                CGRect(x: x, y: originY + half - thickness / 2, width: digitWidth, height: thickness),        // g middle
            ]
            for (bit, rect) in rects.enumerated() where mask & (1 << UInt8(bit)) != 0 { ctx.fill(rect) }
        }
    }
}
