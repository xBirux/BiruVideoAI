import Accelerate
import CoreVideo
import Foundation

/// How a decoded source frame relates to the previous one.
public enum FrameKind: Equatable, Sendable {
    /// A new drawing/picture.
    case unique
    /// Visually the same as the previous frame (no need to upscale again).
    case duplicate
    /// Unique, and starts a new shot (never interpolate across it).
    case cut
}

/// Classifies BGRA 8-bit source frames against the previous one using a
/// 128 px wide Rec.709 luma thumbnail. Reuses its buffers across calls.
public struct FrameAnalyzer: Sendable {
    static let thumbWidth = 128
    static let blockSize = 8

    public let repeatThreshold: Double
    public let cutThreshold: Double

    private var sourceSize = (width: 0, height: 0)
    private var thumbHeight = 0
    private var scaled: [UInt8] = []      // 128 x thumbHeight BGRA
    private var current: [Float] = []     // luma
    private var previous: [Float] = []
    private var hasPrevious = false

    public init(repeatThreshold: Double = 3.0, cutThreshold: Double = 35.0) {
        self.repeatThreshold = repeatThreshold
        self.cutThreshold = cutThreshold
    }

    public mutating func classify(_ bgra: CVPixelBuffer) -> FrameKind {
        let w = CVPixelBufferGetWidth(bgra), h = CVPixelBufferGetHeight(bgra)
        let sizeChanged = hasPrevious && (w, h) != sourceSize
        if (w, h) != sourceSize {
            sourceSize = (w, h)
            thumbHeight = max(1, Int((Double(Self.thumbWidth) * Double(h) / Double(w)).rounded()))
            scaled = [UInt8](repeating: 0, count: Self.thumbWidth * thumbHeight * 4)
            current = [Float](repeating: 0, count: Self.thumbWidth * thumbHeight)
            previous = current
        }
        makeThumbnail(bgra)
        defer { swap(&current, &previous); hasPrevious = true }

        guard hasPrevious else { return .unique }
        if sizeChanged { return .cut }
        let (maxBlock, mean) = diffs()
        if mean > cutThreshold { return .cut }
        return maxBlock < repeatThreshold ? .duplicate : .unique
    }

    /// Downscales to the thumbnail and converts to Rec.709 luma into `current`.
    private mutating func makeThumbnail(_ bgra: CVPixelBuffer) {
        let tw = Self.thumbWidth, th = thumbHeight
        scaled.withUnsafeMutableBytes { dstRaw in
            PixelBuffers.withLocked(bgra, readOnly: true) { src in
                var src = src
                var dst = vImage_Buffer(data: dstRaw.baseAddress, height: vImagePixelCount(th),
                                        width: vImagePixelCount(tw), rowBytes: tw * 4)
                PixelBuffers.check(vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageHighQualityResampling)))
            }
        }
        for i in 0..<(tw * th) {
            let b = Float(scaled[i * 4]), g = Float(scaled[i * 4 + 1]), r = Float(scaled[i * 4 + 2])
            current[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
    }

    /// (largest per-8×8-block mean abs diff, whole-thumbnail mean abs diff)
    /// between `current` and `previous`. Edge blocks use their actual size.
    func diffs() -> (maxBlock: Double, mean: Double) {
        let tw = Self.thumbWidth, th = thumbHeight, bs = Self.blockSize
        var maxBlock = 0.0, total = 0.0
        var by = 0
        while by < th {
            let bh = min(bs, th - by)
            var bx = 0
            while bx < tw {
                let bw = min(bs, tw - bx)
                var sum: Float = 0
                for y in by..<(by + bh) {
                    for x in bx..<(bx + bw) {
                        sum += abs(current[y * tw + x] - previous[y * tw + x])
                    }
                }
                total += Double(sum)
                maxBlock = max(maxBlock, Double(sum) / Double(bw * bh))
                bx += bs
            }
            by += bs
        }
        return (maxBlock, total / Double(tw * th))
    }
}
