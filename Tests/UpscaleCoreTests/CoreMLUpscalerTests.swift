import CoreML
import CoreVideo
import Testing
import UpscaleCore

/// Nearest-neighbour ×4 stand-in for the model: [1,3,256,256] → [1,3,1024,1024] fp16.
private struct NearestRunner: TileRunner {
    func run(_ tile: MLMultiArray) throws -> MLMultiArray {
        let out = try MLMultiArray(shape: [1, 3, 1024, 1024], dataType: .float16)
        let inStrides = tile.strides.map(\.intValue)
        let outStrides = out.strides.map(\.intValue)
        let src = tile.dataPointer.assumingMemoryBound(to: Float16.self)
        let dst = out.dataPointer.assumingMemoryBound(to: Float16.self)
        for c in 0..<3 {
            for y in 0..<1024 {
                for x in 0..<1024 {
                    dst[c * outStrides[1] + y * outStrides[2] + x * outStrides[3]] =
                        src[c * inStrides[1] + (y / 4) * inStrides[2] + (x / 4) * inStrides[3]]
                }
            }
        }
        return out
    }
}

/// Tightly packed BGRA bytes → IOSurface-backed BGRA pixel buffer.
private func makeBGRA(width: Int, height: Int, bytes: [UInt8]) -> CVPixelBuffer {
    let pb = PixelBuffers.make(width: width, height: height, format: kCVPixelFormatType_32BGRA)
    CVPixelBufferLockBaseAddress(pb, [])
    defer { CVPixelBufferUnlockBaseAddress(pb, []) }
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
    for y in 0..<height {
        for i in 0..<(width * 4) { base[y * rowBytes + i] = bytes[(y * width) * 4 + i] }
    }
    return pb
}

/// RGhA pixel buffer → tightly packed RGBA floats.
private func readRGBA(_ pb: CVPixelBuffer) -> [Float] {
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(pb)!
    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
    var out = [Float](repeating: 0, count: w * h * 4)
    for y in 0..<h {
        let row = (base + y * rowBytes).assumingMemoryBound(to: Float16.self)
        for i in 0..<(w * 4) { out[y * w * 4 + i] = Float(row[i]) }
    }
    return out
}

private func isRGhA(_ pb: CVPixelBuffer) -> Bool {
    CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf
        && CVPixelBufferGetIOSurface(pb) != nil
}

@Suite struct CoreMLUpscalerTests {
    @Test func stitchedEqualsWholeImageWithNearestRunner() throws {
        let (w, h) = (300, 170)
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<(w * h * 4)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        let upscaler = CoreMLUpscaler(runner: NearestRunner(), outputScale: 4)
        let out = try upscaler.upscale(makeBGRA(width: w, height: h, bytes: bytes))
        #expect(CVPixelBufferGetWidth(out) == w * 4)
        #expect(CVPixelBufferGetHeight(out) == h * 4)
        #expect(isRGhA(out))
        let rgba = readRGBA(out)
        var maxDiff: Float = 0
        for y in 0..<(h * 4) {
            for x in 0..<(w * 4) {
                let s = ((y / 4) * w + x / 4) * 4  // BGRA
                let o = (y * w * 4 + x) * 4  // RGBA
                let expected: [Float] = [Float(bytes[s + 2]) / 255, Float(bytes[s + 1]) / 255,
                                         Float(bytes[s]) / 255, 1]
                for c in 0..<4 { maxDiff = max(maxDiff, abs(rgba[o + c] - expected[c])) }
            }
        }
        #expect(maxDiff < 1 / 255)
    }

    @Test func outputSizeAndFormat() throws {
        let (w, h) = (853, 480)
        let src = makeBGRA(width: w, height: h, bytes: [UInt8](repeating: 100, count: w * h * 4))
        let x4 = try CoreMLUpscaler(model: .anime, outputScale: 4).upscale(src)
        #expect(CVPixelBufferGetWidth(x4) == 3412)
        #expect(CVPixelBufferGetHeight(x4) == 1920)
        #expect(isRGhA(x4))
        let x2 = try CoreMLUpscaler(model: .anime, outputScale: 2).upscale(src)
        #expect(CVPixelBufferGetWidth(x2) == 1706)
        #expect(CVPixelBufferGetHeight(x2) == 960)
        #expect(isRGhA(x2))
    }

    @Test(arguments: UpscaleModel.allCases)
    func realModelKeepsFlatColor(model: UpscaleModel) throws {
        let grey: UInt8 = 128
        let src = makeBGRA(width: 256, height: 256,
                           bytes: (0..<(256 * 256 * 4)).map { $0 % 4 == 3 ? 255 : grey })
        let out = try CoreMLUpscaler(model: model, outputScale: 4).upscale(src)
        let rgba = readRGBA(out)
        var sum: [Float] = [0, 0, 0]
        for p in 0..<(rgba.count / 4) {
            for c in 0..<3 { sum[c] += rgba[p * 4 + c] }
        }
        let n = Float(rgba.count / 4)
        for c in 0..<3 { #expect(abs(sum[c] / n - Float(grey) / 255) < 0.03) }
    }

    @Test func passthroughConvertsToRGhA() throws {
        let (w, h) = (37, 21)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let probe = (x: 5, y: 7)
        let p = (probe.y * w + probe.x) * 4
        bytes[p] = 10; bytes[p + 1] = 200; bytes[p + 2] = 77; bytes[p + 3] = 255  // B G R A
        // A transparent source pixel must come out opaque with its RGB intact.
        let clear = (x: 30, y: 20)
        let q = (clear.y * w + clear.x) * 4
        bytes[q] = 240; bytes[q + 1] = 3; bytes[q + 2] = 128; bytes[q + 3] = 0
        let upscaler = PassthroughUpscaler()
        #expect(upscaler.factor == 1)
        let out = try upscaler.upscale(makeBGRA(width: w, height: h, bytes: bytes))
        #expect(CVPixelBufferGetWidth(out) == w)
        #expect(CVPixelBufferGetHeight(out) == h)
        #expect(isRGhA(out))
        let rgba = readRGBA(out)
        let expected: [Float] = [77 / 255, 200 / 255, 10 / 255, 1]
        for c in 0..<4 { #expect(abs(rgba[p + c] - expected[c]) <= 1 / 255) }
        let expectedClear: [Float] = [128 / 255, 3 / 255, 240 / 255, 1]
        for c in 0..<4 { #expect(abs(rgba[q + c] - expectedClear[c]) <= 1 / 255) }

        let back = PixelBuffers.toBGRA8(out)
        #expect(CVPixelBufferGetPixelFormatType(back) == kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(back, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(back, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(back)!.assumingMemoryBound(to: UInt8.self)
            + probe.y * CVPixelBufferGetBytesPerRow(back)
        #expect(Array(UnsafeBufferPointer(start: row + probe.x * 4, count: 4)) == [10, 200, 77, 255])
    }
}
