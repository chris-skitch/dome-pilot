import Testing
import Foundation
import AVFoundation
import CoreGraphics
import DomeProtocol
@testable import DomeVideo

private func frame(_ index: Int, at offsetMs: Int, base: ContinuousClock.Instant, jpeg: Data = sampleJPEG) -> VideoFrame {
    VideoFrame(jpeg: jpeg, index: index, receivedAt: base.advanced(by: .milliseconds(offsetMs)))
}

private func tempURL(_ name: String = "rec") -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("DomeVideoTests-\(UUID().uuidString)-\(name).mp4")
}

@Suite struct DecoderTests {
    @Test func rotatesClockwiseAndSwapsDimensions() throws {
        let jpeg = makeJPEG(width: 64, height: 32)
        let img = try #require(FrameDecoder.uprightImage(from: jpeg))
        #expect(img.width == 32)
        #expect(img.height == 64)
        // Source: TL red, TR green, BL blue, BR yellow. Clockwise: TL->TR, TR->BR, BR->BL, BL->TL.
        #expect(nearestCorner(pixel(img, x: 4, y: 4)) == .bottomLeft)          // blue now top-left
        #expect(nearestCorner(pixel(img, x: 28, y: 4)) == .topLeft)            // red now top-right
        #expect(nearestCorner(pixel(img, x: 28, y: 60)) == .topRight)          // green now bottom-right
        #expect(nearestCorner(pixel(img, x: 4, y: 60)) == .bottomRight)        // yellow now bottom-left
    }

    @Test func returnsNilForGarbage() {
        #expect(FrameDecoder.uprightImage(from: Data()) == nil)
        #expect(FrameDecoder.uprightImage(from: Data([0xFF, 0xD8, 0x00, 0x01])) == nil)
    }

    @Test func decodesVGAQuickly() throws {
        let jpeg = makeJPEG(width: 640, height: 480)
        let start = ContinuousClock.now
        for _ in 0..<30 { #expect(FrameDecoder.uprightImage(from: jpeg) != nil) }
        let perFrame = start.duration(to: .now) / 30
        #expect(perFrame < .milliseconds(60))     // far inside a 10-15 fps budget
    }

    @Test func snapshotIsAnUprightJPEG() throws {
        let f = frame(0, at: 0, base: .now, jpeg: makeJPEG(width: 64, height: 32))
        let data = try #require(Snapshot.jpegData(from: f))
        #expect(data.starts(with: [0xFF, 0xD8]))
        let img = try #require(FrameDecoder.decode(data))
        #expect(img.width == 32 && img.height == 64)
        #expect(nearestCorner(pixel(img, x: 28, y: 4)) == .topLeft)
        #expect(Snapshot.jpegData(from: frame(1, at: 0, base: .now, jpeg: Data([1, 2, 3]))) == nil)
    }

    @Test func uprightStreamDecodesAndDropsOldFrames() async throws {
        let feedFrames = StateBroadcaster(frame(-1, at: 0, base: .now), buffer: 1, replaysCurrent: false)
        let stream = UprightFrames.stream(from: feedFrames.stream())
        var it = stream.makeAsyncIterator()
        let base = ContinuousClock.now
        // Keep sending until one comes out (the consumer task may not be listening yet).
        let sender = Task {
            var i = 0
            while !Task.isCancelled {
                feedFrames.send(frame(i, at: i, base: base)); i += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let first = await it.next()
        sender.cancel()
        let out = try #require(first)
        #expect(out.image.width == 32 && out.image.height == 64)
        feedFrames.finish()
    }
}

@Suite struct RecorderTests {
    @Test func writesPlayableFileWithRightDurationAndSize() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let rec = FrameRecorder(outputURL: url)
        let base = ContinuousClock.now
        let jpeg = makeJPEG(width: 160, height: 96)
        // First frame is not at time zero on the clock: the video must still start at zero.
        for i in 0..<6 {
            try await rec.append(frame(i, at: 5_000 + i * 100, base: base, jpeg: jpeg))
        }
        let out = try await rec.finish()
        #expect(out == url)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 0.6) < 0.05)      // five 100 ms gaps plus one closing interval
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size.width == 96 && size.height == 160)      // upright: dimensions swapped
        let codec = try await track.load(.formatDescriptions)
        #expect(!codec.isEmpty)
        #expect(try await asset.load(.isPlayable))
    }

    @Test func identicalOrDecreasingTimesAreNudgedForward() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let rec = FrameRecorder(outputURL: url)
        let base = ContinuousClock.now
        try await rec.append(frame(0, at: 0, base: base))
        try await rec.append(frame(1, at: 0, base: base))
        try await rec.append(frame(2, at: -50, base: base))
        let out = try await rec.finish()
        let asset = AVURLAsset(url: out)
        let seconds = try await asset.load(.duration).seconds
        #expect(seconds > 0 && seconds < 0.1)
        #expect(await rec.framesWritten == 3)
        let reader = try AVAssetReader(asset: asset)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        #expect(times.count == 3, "\(times) \(reader.status.rawValue) \(String(describing: reader.error))")
        #expect(times == times.sorted() && Set(times).count == 3, "\(times)")
        #expect(times.first == 0)
    }

    @Test func finishWithNoFramesThrowsAndLeavesNoFile() async throws {
        let url = tempURL()
        let rec = FrameRecorder(outputURL: url)
        await #expect(throws: FrameRecorderError.noFrames) { _ = try await rec.finish() }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        await #expect(throws: FrameRecorderError.noFrames) { _ = try await rec.finish() }
    }

    @Test func appendAfterFinishThrows() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let rec = FrameRecorder(outputURL: url)
        try await rec.append(frame(0, at: 0, base: .now))
        _ = try await rec.finish()
        await #expect(throws: FrameRecorderError.alreadyFinished) {
            try await rec.append(frame(1, at: 100, base: .now))
        }
        let again = try await rec.finish()          // finishing twice is harmless
        #expect(again == url)
    }

    @Test func undecodableFrameThrowsWithoutCreatingAFile() async throws {
        let url = tempURL()
        let rec = FrameRecorder(outputURL: url)
        await #expect(throws: FrameRecorderError.undecodableFrame) {
            try await rec.append(frame(0, at: 0, base: .now, jpeg: Data([0xFF, 0xD8, 1, 2])))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
