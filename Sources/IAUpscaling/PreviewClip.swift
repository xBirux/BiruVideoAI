import AVFoundation
import CoreGraphics
import Foundation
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

    /// The default start: 10 % into the video (the first frame is often
    /// black), at most 10 s, then clamped.
    static func defaultStart(total: Double, length: Double = defaultLength) -> Double {
        clampStart(min(max(total, 0) * 0.1, 10), total: total, length: length)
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

/// Export speed measured by a preview render.
struct PreviewSpeed: Equatable {
    /// Source frames processed per wall-clock second.
    let sourceFramesPerSecond: Double

    /// `nil` when nothing was measured (empty window or no time elapsed).
    init?(window: CMTimeRange, fps: Double, wallTime: Duration) {
        let seconds = Double(wallTime.components.seconds) + Double(wallTime.components.attoseconds) * 1e-18
        let frames = window.duration.seconds * fps
        guard frames.isFinite, frames > 0, seconds > 0 else { return nil }
        sourceFramesPerSecond = frames / seconds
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

    /// `$TMPDIR/IAUpscalingPreview/`.
    static let standard = PreviewFiles(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("IAUpscalingPreview", isDirectory: true))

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
