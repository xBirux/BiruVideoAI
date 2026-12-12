import AVFoundation
import CoreGraphics
import Foundation
import Synchronization
import UpscaleCore

/// Where the preview clip is in its life.
enum PreviewState: Equatable {
    case idle
    /// Rendering the window; `fraction` is 0…1 of the window.
    case rendering(fraction: Double)
    /// The processed clip (starts at 0) and the source window it covers, as the
    /// pipeline read it (`VideoPipeline.range`): seek the original there.
    case ready(clipURL: URL, range: CMTimeRange)
    /// Spanish message for the UI.
    case failed(String)

    var isRendering: Bool {
        if case .rendering = self { true } else { false }
    }

    /// No render running and no comparison open: a new preview may start and
    /// the window may move.
    var allowsNewPreview: Bool {
        switch self {
        case .idle, .failed: true
        case .rendering, .ready: false
        }
    }
}

/// The preview window on the timeline: pure maths, in seconds.
enum PreviewWindow {
    /// The window length the app uses.
    static let defaultLength: Double = 20

    /// `min(length, total)`: a video shorter than the window is previewed entirely.
    static func duration(total: Double, length: Double = defaultLength) -> Double {
        max(min(length, total), 0)
    }

    /// `start` clamped so the window lies in `[0, total]`.
    static func clampStart(_ start: Double, total: Double, length: Double = defaultLength) -> Double {
        guard start.isFinite else { return 0 }
        let latest = max(total - duration(total: total, length: length), 0)
        return min(max(start, 0), latest)
    }

    /// The default start: 10 % into the video (past black frames, intros and
    /// logos, even in long videos), clamped so the window ends in the video.
    static func defaultStart(total: Double, length: Double = defaultLength) -> Double {
        clampStart(max(total, 0) * 0.1, total: total, length: length)
    }

    /// The source range to render. The pipeline clamps and snaps it again;
    /// read the exact window back from `VideoPipeline.range`.
    static func range(start: Double, total: Double, length: Double = defaultLength,
                      timeScale: CMTimeScale) -> CMTimeRange {
        let scale = timeScale > 0 ? timeScale : 600
        let start = clampStart(start, total: total, length: length)
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: scale),
                           duration: CMTime(seconds: duration(total: total, length: length), preferredTimescale: scale))
    }
}

/// One progress report of a preview render: wall-clock seconds since the
/// render started and the fraction of the window written.
struct RenderSample: Equatable, Sendable {
    let elapsed: Double
    let fraction: Double
}

/// Collects a render's progress reports from the pipeline's thread.
final class RenderSampleLog: Sendable {
    private let samples = Mutex<[RenderSample]>([])

    func append(_ sample: RenderSample) {
        samples.withLock { $0.append(sample) }
    }

    var all: [RenderSample] { samples.withLock { $0 } }
}

/// Export speed measured by a preview render.
struct PreviewSpeed: Equatable {
    /// Source frames processed per wall-clock second.
    let sourceFramesPerSecond: Double

    /// Reports below this fraction of the window are warm-up (first Core ML
    /// predictions, the interpolator's first pair) and are not used.
    static let warmUpFraction = 0.1
    /// The steady-state slope needs reports spanning at least this much of the
    /// window and this much wall time; otherwise the whole wall time is used.
    static let minimumSpan = 0.25
    static let minimumSeconds = 0.3

    /// The steady-state rate: the slope between the first report after warm-up
    /// and the last report before the end. That leaves out the fixed costs a
    /// longer export pays only once (model load, reader and writer setup, the
    /// final flush and `finishWriting`), which would bias the estimate up.
    /// Falls back to `window frames / wallTime` when the reports are too few
    /// or too close together (very short or very fast renders). `nil` when
    /// nothing was measured (empty window or no time elapsed).
    init?(window: CMTimeRange, fps: Double, wallTime: Duration, samples: [RenderSample] = []) {
        let frames = window.duration.seconds * fps
        guard frames.isFinite, frames > 0 else { return nil }
        if let rate = Self.steadyFractionPerSecond(samples) {
            sourceFramesPerSecond = frames * rate
            return
        }
        let seconds = Double(wallTime.components.seconds) + Double(wallTime.components.attoseconds) * 1e-18
        guard seconds > 0 else { return nil }
        sourceFramesPerSecond = frames / seconds
    }

    /// Fraction of the window written per second between warm-up and the end;
    /// `nil` when the reports do not cover enough of the render.
    static func steadyFractionPerSecond(_ samples: [RenderSample]) -> Double? {
        // The fraction-1 report comes after `finishWriting`: not steady state.
        let reports = samples.filter { $0.fraction < 1 && $0.elapsed.isFinite && $0.fraction.isFinite }
            .sorted { $0.elapsed < $1.elapsed }
        guard let last = reports.last,
              let first = reports.first(where: { $0.fraction >= warmUpFraction }) ?? reports.first
        else { return nil }
        let span = last.fraction - first.fraction, seconds = last.elapsed - first.elapsed
        guard span >= minimumSpan, seconds >= minimumSeconds else { return nil }
        return span / seconds
    }

    /// `remaining ≈ source frames of the whole video / measured source fps`.
    func estimatedDuration(for input: InputInfo) -> Duration? {
        let frames = input.duration.seconds * input.fps
        guard frames.isFinite, frames > 0, sourceFramesPerSecond > 0 else { return nil }
        let seconds = frames / sourceFramesPerSecond
        guard seconds.isFinite else { return nil }
        return .milliseconds(Int64((seconds * 1000).rounded()))
    }
}

/// The app's preview temp directory. Every clip (and the pipeline's
/// `.partial` file next to it) lives here; `clear()` empties it.
struct PreviewFiles: Sendable {
    let directory: URL

    /// `$TMPDIR/BiruVideoAIPreview/`.
    static let standard = PreviewFiles(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("BiruVideoAIPreview", isDirectory: true))

    /// A fresh `preview-<UUID>.mp4` (the directory is created if missing).
    func newClipURL() throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("preview-\(UUID().uuidString).mp4")
    }

    /// Removes `url` if it exists; errors are ignored.
    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes everything in the directory (on launch and quit).
    func clear() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in items { try? fm.removeItem(at: item) }
    }

    /// The files in the directory (for tests and diagnostics).
    func contents() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }
}

/// A CGImage handed between tasks (CGImage is immutable).
struct StageImage: @unchecked Sendable {
    let image: CGImage

    /// The original frame at `seconds`, exactly (zero tolerance), with the
    /// track's orientation applied.
    static func frame(of input: InputInfo, at seconds: Double) async throws -> StageImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: input.url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = max(input.duration.seconds - input.frameDuration.seconds, 0)
        let time = CMTime(seconds: min(max(seconds, 0), last), preferredTimescale: 600)
        let (image, _) = try await generator.image(at: time)
        return StageImage(image: image)
    }
}
