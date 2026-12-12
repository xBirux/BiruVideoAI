import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Reads and classifies source frames; only used on its stage's `BlockingQueue`.
///
/// With a `window` (range export), PTS are rebased to its start and the first
/// frame is the one on screen at the start, at PTS 0:
/// - frames before the start (the reader may deliver some: sample boundaries,
///   decode order) are held back; the last of them is the picture shown at the
///   start, unless another frame starts exactly there, and is emitted at 0;
/// - if the reader delivered none, the first frame is moved back to 0.
/// Either way it keeps its end time, so a long hold that began before the
/// range is kept (only shortened to start at 0), and the analyzer and the
/// scheduler never see a time before 0.
final class Decoder: @unchecked Sendable {
    /// A decoded frame not yet classified.
    private struct Raw {
        let pixels: CVPixelBuffer
        var pts: CMTime
        var duration: CMTime
    }

    /// The next decoded sample (`copyNextSampleBuffer`), `nil` at the end.
    private let nextSample: () -> CMSampleBuffer?
    private let dedupe: Bool
    private let fallbackDuration: CMTime
    private let codedSize: (width: Int, height: Int)
    private let window: CMTimeRange?
    private var analyzer = FrameAnalyzer()
    private var index = 0
    /// Range export: the latest frame before the start, not yet emitted.
    private var lead: Raw?
    /// Range export: a frame read after `lead`, emitted next.
    private var stashed: Raw?

    convenience init(output: AVAssetReaderTrackOutput, dedupe: Bool, fallbackDuration: CMTime,
                     codedSize: (width: Int, height: Int), window: CMTimeRange? = nil) {
        self.init(samples: { output.copyNextSampleBuffer() }, dedupe: dedupe, fallbackDuration: fallbackDuration,
                  codedSize: codedSize, window: window)
    }

    /// `samples`: decoded samples in presentation order (tests feed their own).
    init(samples: @escaping () -> CMSampleBuffer?, dedupe: Bool, fallbackDuration: CMTime,
         codedSize: (width: Int, height: Int), window: CMTimeRange? = nil) {
        nextSample = samples
        self.dedupe = dedupe
        self.fallbackDuration = fallbackDuration
        self.codedSize = codedSize
        self.window = window
    }

    /// The next decoded frame, or `nil` at the end of the track.
    func next() throws -> StageFrame? {
        if let frame = stashed {
            stashed = nil
            return try classify(frame)
        }
        while let sample = nextSample() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            var pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isNumeric else { throw PipelineError.reading("frame \(index) has no timestamp") }
            var duration = CMSampleBufferGetDuration(sample)
            if !(duration.isNumeric && duration > .zero) { duration = fallbackDuration }
            guard let window else { return try classify(Raw(pixels: pixels, pts: pts, duration: duration)) }

            pts = pts - window.start
            // The reader stops at the range's end; never schedule past it.
            guard pts < window.duration else { continue }
            let frame = Raw(pixels: pixels, pts: pts, duration: duration)
            guard index == 0 else { return try classify(frame) }
            if pts < .zero {
                lead = frame
                continue
            }
            if let first = lead, pts > .zero {
                // `lead` is on screen at the start: emit it first, this one next.
                lead = nil
                stashed = frame
                return try classify(Self.atStart(first))
            }
            lead = nil
            return try classify(Self.atStart(frame))
        }
        if let first = lead {
            lead = nil
            return try classify(Self.atStart(first))
        }
        return nil
    }

    /// `frame` moved to PTS 0, keeping its end time when that is after 0.
    private static func atStart(_ frame: Raw) -> Raw {
        let end = frame.pts + frame.duration
        return Raw(pixels: frame.pixels, pts: .zero, duration: end > .zero ? end : frame.duration)
    }

    private func classify(_ frame: Raw) throws -> StageFrame {
        if index == 0 {
            // The plan and the upscaler/interpolator sizes come from the coded size.
            let w = CVPixelBufferGetWidth(frame.pixels), h = CVPixelBufferGetHeight(frame.pixels)
            guard (w, h) == codedSize else { throw PipelineError.decodedSize(expected: codedSize, got: (w, h)) }
        }
        let kind = analyzer.classify(frame.pixels)
        // Same rule as the scheduler: duplicates reuse the previous upscaled frame.
        let needsUpscale = !dedupe || kind != .duplicate || index == 0
        defer { index += 1 }
        return StageFrame(source: SourceFrame(index: index, pts: frame.pts, kind: kind),
                          duration: frame.duration, pixels: needsUpscale ? frame.pixels : nil)
    }
}
