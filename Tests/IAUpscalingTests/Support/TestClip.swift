import AVFoundation
import CoreVideo
import Foundation
@testable import IAUpscaling
@testable import UpscaleCore

/// Small synthetic H.264 clips for the app tests: a white square moving over
/// dark grey, no audio. (`UpscaleCoreTests` has a richer generator; test
/// targets cannot share sources.)
enum TestClip {
    struct Failure: Error { let message: String }

    /// Writes `seconds × fps` frames to a fresh temp directory.
    static func make(width: Int = 160, height: Int = 96, fps: Int = 24, seconds: Int) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iau-apptest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("clip.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure(message: "startWriting") }
        writer.startSession(atSourceTime: .zero)
        let count = fps * seconds
        var next = 0
        while next < count {
            guard input.isReadyForMoreMediaData else {
                if writer.status == .failed { throw writer.error ?? Failure(message: "writer failed") }
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            var pb: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buffer = pb
            else { throw Failure(message: "pixel buffer") }
            draw(buffer, width: width, height: height, frame: next)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(next), timescale: Int32(fps)))
            else { throw writer.error ?? Failure(message: "append") }
            next += 1
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure(message: "finish") }
        return url
    }

    private static func draw(_ buffer: CVPixelBuffer, width: Int, height: Int, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let side = min(16, width, height)
        let x0 = (frame * 3) % max(width - side, 1), y0 = (height - side) / 2
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                row[x] = y >= y0 && y < y0 + side && x >= x0 && x < x0 + side ? 0xFFFF_FFFF : 0xFF28_2828
            }
        }
    }

    /// Number of video samples in `url`.
    static func frameCount(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure(message: "read") }
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { frames += 1 }
        }
        return frames
    }

    /// A fresh, empty preview directory.
    static func previewFiles() -> PreviewFiles {
        PreviewFiles(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("iau-preview-\(UUID().uuidString)", isDirectory: true))
    }
}

/// Always fails, so a render ends in `.failed`.
struct FailingX2Upscaler: FrameUpscaler {
    struct Failure: Error {}
    let factor = 2

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        throw Failure()
    }
}

/// `SlowX2Upscaler` whose first frame takes `first` (a model load), the
/// others `rest`.
final class SlowStartX2Upscaler: FrameUpscaler, @unchecked Sendable {
    let factor = 2
    private let first: Duration
    private let rest: SlowX2Upscaler
    private let lock = NSLock()
    private var started = false

    init(first: Duration, rest: Duration) {
        self.first = first
        self.rest = SlowX2Upscaler(delay: rest)
    }

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let isFirst = lock.withLock { () -> Bool in
            defer { started = true }
            return !started
        }
        if isFirst { Thread.sleep(forTimeInterval: SlowX2Upscaler.seconds(first)) }
        return try rest.upscale(src)
    }
}

/// Nearest-neighbour ×2 that sleeps per frame, so a render can be caught
/// mid-way.
struct SlowX2Upscaler: FrameUpscaler {
    let factor = 2
    var delay: Duration = .milliseconds(20)

    static func seconds(_ d: Duration) -> Double {
        Double(d.components.attoseconds) * 1e-18 + Double(d.components.seconds)
    }

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        Thread.sleep(forTimeInterval: Self.seconds(delay))
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        let same = try PixelBuffers.tryMake(width: w, height: h, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.convertBGRA8ToRGhA(src, into: same)
        let dst = try PixelBuffers.tryMake(width: 2 * w, height: 2 * h, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.withLocked(same, readOnly: true) { s in
            PixelBuffers.withLocked(dst, readOnly: false) { d in
                for y in 0..<(2 * h) {
                    let sRow = (s.data + (y / 2) * s.rowBytes).assumingMemoryBound(to: UInt64.self)
                    let dRow = (d.data + y * d.rowBytes).assumingMemoryBound(to: UInt64.self)
                    for x in 0..<(2 * w) { dRow[x] = sRow[x / 2] }
                }
            }
        }
        return dst
    }
}
