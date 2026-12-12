import Accelerate
import CoreVideo
import Foundation

/// How a decoded source frame relates to the ones before it.
public enum FrameKind: Equatable, Sendable {
    /// A new drawing/picture.
    case unique
    /// Visually the same as the last non-duplicate frame (no need to upscale again).
    case duplicate
    /// Unique, and starts a new shot (differs strongly from the immediately
    /// previous frame; never interpolate across it).
    case cut
}

/// Classifies BGRA 8-bit source frames using a 256 px wide Rec.709 luma
/// thumbnail. Reuses its buffers across calls.
///
/// Two references are kept:
/// - the cut test (whole-thumbnail mean abs diff > `cutThreshold`) compares
///   against the immediately previous frame;
/// - the repeat test (every 8×8 block's mean abs diff < `repeatThreshold`)
///   compares against the last *non-duplicate* frame, so slow fades and pans
///   that change less than the threshold per frame still accumulate into a
///   `.unique` frame instead of freezing the picture.
public struct FrameAnalyzer: Sendable {
    static let thumbWidth = 256
    static let blockSize = 8

    public let repeatThreshold: Double
    public let cutThreshold: Double

    private var sourceSize = (width: 0, height: 0)
    private var thumbHeight = 0
    private var scaled: [UInt8] = []      // thumbWidth x thumbHeight BGRA
    private var current: [Float] = []     // luma
    /// The immediately previous frame (cut test).
    private var previous: [Float] = []
    /// The last unique/cut frame (repeat test).
    private var reference: [Float] = []
    private var hasPrevious = false

    public init(repeatThreshold: Double = 3.0, cutThreshold: Double = 25.0) {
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
            // Separate storage for each, so in-place writes never copy.
            let count = Self.thumbWidth * thumbHeight
            current = [Float](repeating: 0, count: count)
            previous = [Float](repeating: 0, count: count)
            reference = [Float](repeating: 0, count: count)
        }
        makeThumbnail(bgra)
        let kind = classifyCurrent(sizeChanged: sizeChanged)
        // The repeat reference only moves on frames that are not duplicates
        // (copied in place: the three buffers never share storage).
        if kind != .duplicate { reference.withUnsafeMutableBufferPointer { _ = $0.update(fromContentsOf: current) } }
        swap(&current, &previous)
        hasPrevious = true
        return kind
    }

    private func classifyCurrent(sizeChanged: Bool) -> FrameKind {
        guard hasPrevious else { return .unique }
        if sizeChanged { return .cut }
        if diffs(against: previous).mean > cutThreshold { return .cut }
        return diffs(against: reference).maxBlock < repeatThreshold ? .duplicate : .unique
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
    /// between `current` and `other`. Edge blocks use their actual size.
    func diffs(against other: [Float]) -> (maxBlock: Double, mean: Double) {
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
                        sum += abs(current[y * tw + x] - other[y * tw + x])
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
