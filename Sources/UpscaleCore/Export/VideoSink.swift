import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// The video end of the writer: RGhA → BGRA (cropped to the output size) into
/// pooled buffers, appends at the given PTS, and reports progress.
final class VideoSink {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let abort = AbortSignal()
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let plan: OutputPlan
    private let duration: Double
    private let pool = PixelBufferPool(format: kCVPixelFormatType_32BGRA)
    /// Last converted unique frame, reused while the scheduler holds it.
    private var cached: (sourceIndex: Int, buffer: CVPixelBuffer)?

    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant
    private var lastReport: ContinuousClock.Instant?
    private var samples: [(time: ContinuousClock.Instant, frames: Int)] = []
    private var framesWritten = 0
    private var lastPTS = CMTime.zero

    static let reportInterval = Duration.milliseconds(100)
    static let rateWindow = Duration.seconds(2)

    init(writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor,
         plan: OutputPlan, duration: CMTime) {
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.plan = plan
        self.duration = duration.seconds
        start = clock.now
    }

    /// Writes one output frame. `sourceIndex` identifies an upscaled source
    /// frame (repeated copies reuse its conversion); `nil` for interpolated ones.
    func write(_ frame: CVPixelBuffer, sourceIndex: Int?, pts: CMTime,
               progress: (ExportProgress) -> Void) async throws {
        let bgra: CVPixelBuffer
        if let sourceIndex, let cached, cached.sourceIndex == sourceIndex {
            bgra = cached.buffer
        } else {
            let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
            guard w >= plan.width, h >= plan.height else {
                throw PipelineError.frameSize(expected: (plan.width, plan.height), got: (w, h))
            }
            bgra = try pool.buffer(width: plan.width, height: plan.height)
            try PixelBuffers.convertToBGRA8(frame, into: bgra)
            Self.tagRec709(bgra)
            cached = sourceIndex.map { ($0, bgra) }
        }
        try await VideoPipeline.waitUntilReady(input, writer: writer, abort: abort)
        guard adaptor.append(bgra, withPresentationTime: pts) else {
            throw PipelineError.writing(VideoPipeline.describe(writer.error))
        }
        framesWritten += 1
        lastPTS = pts

        let now = clock.now
        if lastReport.map({ now - $0 >= Self.reportInterval }) ?? true {
            lastReport = now
            progress(makeProgress(now: now, fraction: fraction))
        }
    }

    func reportFinished(_ progress: (ExportProgress) -> Void) {
        let p = makeProgress(now: clock.now, fraction: 1)
        progress(ExportProgress(fraction: 1, framesPerSecond: p.framesPerSecond, remaining: .zero))
    }

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(lastPTS.seconds / duration, 0), 1)
    }

    private func makeProgress(now: ContinuousClock.Instant, fraction: Double) -> ExportProgress {
        samples.append((now, framesWritten))
        while samples.count > 2, now - samples[1].time >= Self.rateWindow { samples.removeFirst() }
        let elapsed = (now - start) / .seconds(1)
        let window = (now - samples[0].time) / .seconds(1)
        let fps = window >= 0.25
            ? Double(framesWritten - samples[0].frames) / window
            : (elapsed > 0 ? Double(framesWritten) / elapsed : 0)
        let remaining: Duration? = fraction > 0 ? .seconds(elapsed * (1 - fraction) / fraction) : nil
        return ExportProgress(fraction: fraction, framesPerSecond: fps, remaining: remaining)
    }

    private static func tagRec709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                              .shouldPropagate)
    }
}
