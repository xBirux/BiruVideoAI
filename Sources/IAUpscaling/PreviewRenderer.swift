import AVFoundation
import CoreGraphics
import UpscaleCore

/// A CGImage handed between tasks (CGImage is immutable).
struct Frame: @unchecked Sendable {
    let image: CGImage
}

/// Grabs single frames and upscales them with the real Core ML model, off the
/// main actor. Keeps the last loaded upscaler so repeated previews with the
/// same model and scale skip the model load. The key is (model, scale), not the
/// file: Anime and Anime (suave) are different models, and Anime loads a
/// different file at 2× and 4×.
actor PreviewRenderer {
    struct Result: Sendable {
        let before: Frame
        /// `nil` when the scale is `.off` (nothing to upscale).
        let after: Frame?
    }

    private var cached: (model: UpscaleModel, factor: Int, upscaler: CoreMLUpscaler)?

    /// The frame at `seconds`, exactly (zero tolerance), with the track's
    /// orientation applied.
    nonisolated static func frame(of input: InputInfo, at seconds: Double) async throws -> Frame {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: input.url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = max(input.duration.seconds - input.frameDuration.seconds, 0)
        let time = CMTime(seconds: min(max(seconds, 0), last), preferredTimescale: 600)
        let (image, _) = try await generator.image(at: time)
        return Frame(image: image)
    }

    func render(_ input: InputInfo, at seconds: Double, model: UpscaleModel, scale: ScaleOption) async throws -> Result {
        let source = try await Self.frame(of: input, at: seconds)
        let space = Self.rgbSpace(of: source.image)
        // Both sides go through the same BGRA buffer and colour space, so the
        // comparison differs only by the upscaling.
        let buffer = try PixelBuffers.bgra8(from: source.image, colorSpace: space)
        let before = Frame(image: try PixelBuffers.cgImage(from: buffer, colorSpace: space))
        guard scale != .off else { return Result(before: before, after: nil) }

        try Task.checkCancellation()
        let upscaled = try upscaler(model: model, factor: scale.rawValue).upscale(buffer)
        let after = Frame(image: try PixelBuffers.cgImage(from: upscaled, colorSpace: space))
        return Result(before: before, after: after)
    }

    private func upscaler(model: UpscaleModel, factor: Int) throws -> CoreMLUpscaler {
        if let cached, cached.model == model, cached.factor == factor { return cached.upscaler }
        cached = nil  // release the previous model before loading the next
        let upscaler = try CoreMLUpscaler(model: model, outputScale: factor)
        cached = (model, factor, upscaler)
        return upscaler
    }

    private static func rgbSpace(of image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }
}
