import Foundation
import AVFoundation
import CoreGraphics
import CoreVideo

public enum FrameRecorderError: Error, Sendable, Equatable, CustomStringConvertible {
    case noFrames
    case alreadyFinished
    case undecodableFrame
    case writerFailed(String)

    public var description: String {
        switch self {
        case .noFrames: "No frames were recorded, so no video file was written."
        case .alreadyFinished: "The recording is already finished."
        case .undecodableFrame: "A frame could not be decoded."
        case .writerFailed(let message): "Video writer failed: \(message)"
        }
    }
}

/// Records upright frames to an H.264 .mp4, timed by `receivedAt`.
///
/// The file is only created when the first frame arrives; the video size is taken from it
/// (rounded down to even numbers, as H.264 wants). Later frames of another size are scaled.
public actor FrameRecorder {
    /// One tick is 1/600 s, the usual media timescale for video, so 100 ms is exactly 60 ticks.
    private static let timescale: CMTimeScale = 600

    private let outputURL: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = (width: 0, height: 0)
    private var firstTime: ContinuousClock.Instant?
    private var lastPTS: Int64 = -1
    private var lastStep: Int64 = 60
    private var frameCount = 0
    private var finished = false
    private var failedEmpty = false

    public init(outputURL: URL) { self.outputURL = outputURL }

    public var framesWritten: Int { frameCount }

    public func append(_ frame: VideoFrame) async throws {
        if finished { throw FrameRecorderError.alreadyFinished }
        guard let image = FrameDecoder.uprightImage(from: frame.jpeg) else { throw FrameRecorderError.undecodableFrame }
        if writer == nil { try startWriter(width: image.width, height: image.height) }
        guard let writer, let input, let adaptor else { throw FrameRecorderError.writerFailed("not started") }

        let origin = firstTime ?? frame.receivedAt
        if firstTime == nil { firstTime = origin }
        let ticks = Self.ticks(origin.duration(to: frame.receivedAt))
        var pts = max(ticks, 0)
        if pts <= lastPTS { pts = lastPTS + 1 }
        if lastPTS >= 0 { lastStep = pts - lastPTS }

        try await waitUntilReady(input, writer)
        let buffer = try makePixelBuffer(from: image, adaptor: adaptor)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: pts, timescale: Self.timescale)) else {
            throw FrameRecorderError.writerFailed(writer.error?.localizedDescription ?? "append failed")
        }
        lastPTS = pts
        frameCount += 1
    }

    /// Finalises the file and returns its URL.
    public func finish() async throws -> URL {
        if finished {
            if failedEmpty { throw FrameRecorderError.noFrames }
            return outputURL
        }
        finished = true
        guard let writer, let input, frameCount > 0 else {
            failedEmpty = true
            throw FrameRecorderError.noFrames
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: lastPTS + max(lastStep, 1), timescale: Self.timescale))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finishWriting { done.resume() }
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw FrameRecorderError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
        return outputURL
    }

    // MARK: - Internals

    private static func ticks(_ d: Duration) -> Int64 {
        let c = d.components
        let fraction = (Double(c.attoseconds) / 1e18 * Double(timescale)).rounded()
        return c.seconds * Int64(timescale) + Int64(fraction)
    }

    private func startWriter(width: Int, height: Int) throws {
        let w = max(width & ~1, 2), h = max(height & ~1, 2)
        try? FileManager.default.removeItem(at: outputURL)
        do {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: w,
                AVVideoHeightKey: h,
                // No B-frames: presentation order equals decode order, so the timestamps
                // we give are the timestamps in the file.
                AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
            guard writer.canAdd(input) else { throw FrameRecorderError.writerFailed("cannot add video input") }
            writer.add(input)
            guard writer.startWriting() else {
                throw FrameRecorderError.writerFailed(writer.error?.localizedDescription ?? "startWriting failed")
            }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer; self.input = input; self.adaptor = adaptor
            self.size = (w, h)
        } catch let error as FrameRecorderError {
            throw error
        } catch {
            throw FrameRecorderError.writerFailed(error.localizedDescription)
        }
    }

    private func waitUntilReady(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed {
                throw FrameRecorderError.writerFailed(writer.error?.localizedDescription ?? "failed")
            }
            waited += 1
            if waited > 2000 { throw FrameRecorderError.writerFailed("encoder did not accept frames") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func makePixelBuffer(from image: CGImage, adaptor: AVAssetWriterInputPixelBufferAdaptor) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        }
        if buffer == nil {
            CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, nil, &buffer)
        }
        guard let buffer else { throw FrameRecorderError.writerFailed("no pixel buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: size.width, height: size.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw FrameRecorderError.writerFailed("no drawing context") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return buffer
    }
}
