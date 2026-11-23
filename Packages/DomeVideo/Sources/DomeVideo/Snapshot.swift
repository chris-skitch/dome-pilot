import Foundation
import CoreGraphics
import ImageIO

/// Encodes one upright frame as JPEG data ready for the photo library.
public enum Snapshot {
    public static let quality: Double = 0.9

    public static func jpegData(from frame: VideoFrame) -> Data? {
        guard let image = FrameDecoder.uprightImage(from: frame.jpeg) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
