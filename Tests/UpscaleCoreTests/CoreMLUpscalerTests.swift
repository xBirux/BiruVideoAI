import CoreML
import CoreVideo
import Testing
@testable import UpscaleCore

/// Nearest-neighbour ×`scale` stand-in for the model: [1,3,256,256] → [1,3,256·scale,256·scale] fp16.
private struct NearestRunner: TileRunner {
    var scale = 4

    func run(_ tile: MLMultiArray) throws -> MLMultiArray {
        let side = 256 * scale
        let out = try MLMultiArray(shape: [1, 3, side, side] as [NSNumber], dataType: .float16)
        let inStrides = tile.strides.map(\.intValue)
        let outStrides = out.strides.map(\.intValue)
        let src = tile.dataPointer.assumingMemoryBound(to: Float16.self)
        let dst = out.dataPointer.assumingMemoryBound(to: Float16.self)
        for c in 0..<3 {
            for y in 0..<side {
                for x in 0..<side {
                    dst[c * outStrides[1] + y * outStrides[2] + x * outStrides[3]] =
                        src[c * inStrides[1] + (y / scale) * inStrides[2] + (x / scale) * inStrides[3]]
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
    /// Native ×2 and ×4 models: the stitched tiles equal a whole-image nearest upscale.
    @Test(arguments: [2, 4])
    func stitchedEqualsWholeImageWithNearestRunner(scale: Int) throws {
        let (w, h) = (300, 170)
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<(w * h * 4)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        let upscaler = CoreMLUpscaler(runner: NearestRunner(scale: scale), outputScale: scale, modelScale: scale)
        #expect(upscaler.factor == scale && upscaler.modelScale == scale)
        let out = try upscaler.upscale(makeBGRA(width: w, height: h, bytes: bytes))
        #expect(CVPixelBufferGetWidth(out) == w * scale)
        #expect(CVPixelBufferGetHeight(out) == h * scale)
        #expect(isRGhA(out))
        let rgba = readRGBA(out)
        var maxDiff: Float = 0
        for y in 0..<(h * scale) {
            for x in 0..<(w * scale) {
                let s = ((y / scale) * w + x / scale) * 4  // BGRA
                let o = (y * w * scale + x) * 4  // RGBA
                let expected: [Float] = [Float(bytes[s + 2]) / 255, Float(bytes[s + 1]) / 255,
                                         Float(bytes[s]) / 255, 1]
                for c in 0..<4 { maxDiff = max(maxDiff, abs(rgba[o + c] - expected[c])) }
            }
        }
        #expect(maxDiff < 1 / 255)
    }

    /// A ×4 model asked for ×2 goes through the ×4 intermediate and a Lanczos
    /// downscale: 8×8 blocks of flat colour keep their colour away from block edges.
    @Test func x4ModelAtX2DownscalesTheX4Result() throws {
        let (w, h, block) = (300, 170, 8)
        var rng = SystemRandomNumberGenerator()
        let (bw, bh) = ((w + block - 1) / block, (h + block - 1) / block)
        let colours = (0..<(bw * bh * 3)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let b = ((y / block) * bw + x / block) * 3, p = (y * w + x) * 4
                bytes[p] = colours[b + 2]; bytes[p + 1] = colours[b + 1]; bytes[p + 2] = colours[b]  // B G R
            }
        }
        let upscaler = CoreMLUpscaler(runner: NearestRunner(scale: 4), outputScale: 2, modelScale: 4)
        #expect(upscaler.factor == 2 && upscaler.modelScale == 4)
        let out = try upscaler.upscale(makeBGRA(width: w, height: h, bytes: bytes))
        #expect(CVPixelBufferGetWidth(out) == w * 2)
        #expect(CVPixelBufferGetHeight(out) == h * 2)
        #expect(isRGhA(out))
        let rgba = readRGBA(out)
        var maxDiff: Float = 0, checked = 0
        let side = block * 2  // a block at ×2
        for by in 0..<(h / block) {
            for bx in 0..<(w / block) {
                let b = (by * bw + bx) * 3
                let expected: [Float] = [Float(colours[b]) / 255, Float(colours[b + 1]) / 255,
                                         Float(colours[b + 2]) / 255, 1]
                // The 4×4 centre of the 16×16 block: farther than the Lanczos support from any edge.
                for y in (by * side + 6)..<(by * side + 10) {
                    for x in (bx * side + 6)..<(bx * side + 10) {
                        let o = (y * w * 2 + x) * 4
                        for c in 0..<4 { maxDiff = max(maxDiff, abs(rgba[o + c] - expected[c])) }
                        checked += 1
                    }
                }
            }
        }
        #expect(checked == (w / block) * (h / block) * 16)
        #expect(maxDiff < 1.5 / 255)
    }

    /// A runner whose output is not 256·modelScale is reported, not mis-stitched.
    @Test func runnerOutputMustMatchModelScale() throws {
        let src = makeBGRA(width: 40, height: 30, bytes: [UInt8](repeating: 90, count: 40 * 30 * 4))
        let upscaler = CoreMLUpscaler(runner: NearestRunner(scale: 4), outputScale: 2, modelScale: 2)
        #expect(throws: UpscalerError.self) { try upscaler.upscale(src) }
    }

    /// Real models: `.anime` is Real-CUGAN with native ×2 and ×4 files; `.animeSoft`
    /// (AnimeV3) and the general models are ×4 and reach ×2 through Lanczos.
    @Test(arguments: [(UpscaleModel.anime, 2, 4), (.animeSoft, 4, 4), (.generalMedium, 4, 4)])
    func outputSizeAndFormat(model: UpscaleModel, modelScaleAtX2: Int, modelScaleAtX4: Int) throws {
        let (w, h) = (853, 480)
        let src = makeBGRA(width: w, height: h, bytes: [UInt8](repeating: 100, count: w * h * 4))
        let up4 = try CoreMLUpscaler(model: model, outputScale: 4)
        #expect(up4.factor == 4 && up4.modelScale == modelScaleAtX4)
        let x4 = try up4.upscale(src)
        #expect(CVPixelBufferGetWidth(x4) == 3412)
        #expect(CVPixelBufferGetHeight(x4) == 1920)
        #expect(isRGhA(x4))
        let up2 = try CoreMLUpscaler(model: model, outputScale: 2)
        #expect(up2.factor == 2 && up2.modelScale == modelScaleAtX2)
        let x2 = try up2.upscale(src)
        #expect(CVPixelBufferGetWidth(x2) == 1706)
        #expect(CVPixelBufferGetHeight(x2) == 960)
        #expect(isRGhA(x2))
    }

    @Test(arguments: UpscaleModel.allCases, [2, 4])
    func realModelKeepsFlatColor(model: UpscaleModel, scale: Int) throws {
        let grey: UInt8 = 128
        let src = makeBGRA(width: 256, height: 256,
                           bytes: (0..<(256 * 256 * 4)).map { $0 % 4 == 3 ? 255 : grey })
        let out = try CoreMLUpscaler(model: model, outputScale: scale).upscale(src)
        #expect(CVPixelBufferGetWidth(out) == 256 * scale && CVPixelBufferGetHeight(out) == 256 * scale)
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

        let back = try PixelBuffers.tryToBGRA8(out)
        #expect(CVPixelBufferGetPixelFormatType(back) == kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(back, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(back, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(back)!.assumingMemoryBound(to: UInt8.self)
            + probe.y * CVPixelBufferGetBytesPerRow(back)
        #expect(Array(UnsafeBufferPointer(start: row + probe.x * 4, count: 4)) == [10, 200, 77, 255])
    }
}
