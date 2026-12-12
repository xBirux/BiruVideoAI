import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

/// Black RGhA frame with an opaque white `side`×`side` square at (`x`, `y`).
private func squareFrame(width: Int, height: Int, x: Int, y: Int, side: Int = 64) -> CVPixelBuffer {
    let pb = PixelBuffers.make(width: width, height: height, format: kCVPixelFormatType_64RGBAHalf)
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let base = CVPixelBufferGetBaseAddress(pb)!
    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
    for row in 0..<height {
        let p = (base + row * rowBytes).assumingMemoryBound(to: Float16.self)
        let inRows = (y..<(y + side)).contains(row)
        for col in 0..<width {
            let v: Float16 = inRows && (x..<(x + side)).contains(col) ? 1 : 0
            p[col * 4] = v
            p[col * 4 + 1] = v
            p[col * 4 + 2] = v
            p[col * 4 + 3] = 1
        }
    }
    return pb
}

/// Centroid of the pixels whose Rec.709 luminance exceeds 0.5 (nil if none).
private func brightCentroid(_ pb: CVPixelBuffer) -> (x: Double, y: Double, count: Int)? {
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(pb)!
    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
    var sx = 0.0, sy = 0.0, n = 0
    for row in 0..<h {
        let p = (base + row * rowBytes).assumingMemoryBound(to: Float16.self)
        for col in 0..<w {
            let luma = 0.2126 * Float(p[col * 4]) + 0.7152 * Float(p[col * 4 + 1]) + 0.0722 * Float(p[col * 4 + 2])
            if luma > 0.5 { sx += Double(col); sy += Double(row); n += 1 }
        }
    }
    return n == 0 ? nil : (sx / Double(n), sy / Double(n), n)
}

@Suite(.serialized) struct AppleFrameInterpolatorTests {
    static let (width, height) = (640, 360)
    static let squareY = 148

    @Test func midFrameIsBetween() async throws {
        let interpolator = try AppleFrameInterpolator(width: Self.width, height: Self.height)
        let a = squareFrame(width: Self.width, height: Self.height, x: 100, y: Self.squareY)
        let b = squareFrame(width: Self.width, height: Self.height, x: 200, y: Self.squareY)
        let out = try await interpolator.interpolate(a, b, phases: [0.5], sequential: false)
        try #require(out.count == 1)
        let centroid = try #require(brightCentroid(out[0]))
        // The square's left edge moves 100 → 200, so at phase 0.5 it should sit
        // at 150 ± 10; its centroid is the left edge + 31.5 (64 px wide).
        let leftEdge = centroid.x - 31.5
        #expect((140.0...160.0).contains(leftEdge))
        #expect(abs(centroid.y - (Double(Self.squareY) + 31.5)) < 10)
    }

    @Test func phaseCountMatches() async throws {
        let interpolator = try AppleFrameInterpolator(width: Self.width, height: Self.height)
        let a = squareFrame(width: Self.width, height: Self.height, x: 100, y: Self.squareY)
        let b = squareFrame(width: Self.width, height: Self.height, x: 200, y: Self.squareY)
        let out = try await interpolator.interpolate(a, b, phases: [0.25, 0.5, 0.75], sequential: false)
        #expect(out.count == 3)
        for pb in out {
            #expect(CVPixelBufferGetWidth(pb) == Self.width)
            #expect(CVPixelBufferGetHeight(pb) == Self.height)
            #expect(CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf)
            #expect(CVPixelBufferGetIOSurface(pb) != nil)
        }
    }
}
