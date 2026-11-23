import Foundation
import CoreGraphics
import ImageIO

/// Decodes and rotates a frame 90 degrees clockwise for display.
///
/// The unit sends its frames on their side; turning them clockwise makes them upright.
/// No state is kept between calls, so it is safe to call from any thread.
public enum FrameDecoder {
    /// Decodes a JPEG without rotating it.
    public static func decode(_ jpeg: Data) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    /// Decodes `jpeg` and returns it rotated 90 degrees clockwise (width and height swap).
    public static func uprightImage(from jpeg: Data) -> CGImage? {
        guard let image = decode(jpeg) else { return nil }
        return rotatedClockwise(image)
    }

    /// Rotates an image 90 degrees clockwise into an opaque sRGB bitmap.
    public static func rotatedClockwise(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        // Context is y-up; a negative angle turns clockwise.
        context.translateBy(x: 0, y: CGFloat(w))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}
