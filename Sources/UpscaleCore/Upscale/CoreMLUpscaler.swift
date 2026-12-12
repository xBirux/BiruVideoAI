import Accelerate
import CoreML
import CoreVideo
import Foundation

/// Tiled Core ML upscaler. Splits the frame into overlapping 256×256 tiles
/// (`TileGrid`), runs each through the model (native ×2 or ×4) and stitches the
/// crops into an RGhA buffer. When the model's scale equals the output scale the
/// tiles are written directly; a ×4 model asked for ×2 writes a ×4 intermediate
/// that is Lanczos-downscaled with vImage.
///
/// `upscale` is serialised with an internal lock: scratch buffers are reused
/// across calls, so one instance processes one frame at a time.
public final class CoreMLUpscaler: FrameUpscaler, @unchecked Sendable {
    public let factor: Int
    /// Scale of the model itself (each 256 tile becomes 256·modelScale).
    public let modelScale: Int

    private static let tile = 256

    private let runner: TileRunner
    private let lock = NSLock()
    private let outputPool = PixelBufferPool(format: kCVPixelFormatType_64RGBAHalf)
    /// Reused `[1,3,256,256]` fp16 model input.
    private var input: MLMultiArray?
    /// Source as fp16 planes R, G, B (each width·height), and its 8-bit staging planes.
    private var planes: [Float16] = []
    private var planes8: [UInt8] = []
    /// ×`modelScale` intermediate when `factor < modelScale`.
    private var fullRes: CVPixelBuffer?

    /// Loads the file `model` uses for `outputScale` (see `UpscaleModel.file(forScale:)`).
    /// `computeUnits` defaults to CPU + Neural Engine: docs/benchmarks.md shows it is as
    /// fast as or slightly faster than `.all`, and ~1.7× faster than the GPU.
    public convenience init(model: UpscaleModel, outputScale: Int,
                            computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let file = model.file(forScale: outputScale)
        let mlModel = try Self.loadModel(fileName: file.fileName, nativeScale: file.nativeScale,
                                         computeUnits: computeUnits)
        self.init(runner: try CoreMLTileRunner(model: mlModel, outputSide: Self.tile * file.nativeScale),
                  outputScale: outputScale, modelScale: file.nativeScale)
    }

    /// `modelScale` is what `runner` produces per tile (256 → 256·modelScale);
    /// `outputScale` must not exceed it. Equal scales write the tiles directly;
    /// a ×4 model asked for ×2 is Lanczos-downscaled.
    public init(runner: TileRunner, outputScale: Int, modelScale: Int) {
        precondition(outputScale == 2 || outputScale == 4, "outputScale must be 2 or 4")
        precondition(modelScale == 2 || modelScale == 4, "modelScale must be 2 or 4")
        precondition(modelScale >= outputScale, "modelScale must be >= outputScale")
        self.runner = runner
        self.factor = outputScale
        self.modelScale = modelScale
    }

    /// Loads `<fileName>.mlmodelc` and checks that its `output` is
    /// `[1, 3, 256·nativeScale, 256·nativeScale]`, so a wrong or stale model file
    /// fails here with a clear error instead of on the first tile.
    static func loadModel(fileName: String, nativeScale: Int, computeUnits: MLComputeUnits) throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let model = try MLModel(contentsOf: ModelCatalog.url(fileName: fileName), configuration: config)
        let side = tile * nativeScale
        let expected = [1, 3, side, side]
        let shape = model.modelDescription.outputDescriptionsByName["output"]?
            .multiArrayConstraint?.shape.map(\.intValue)
        guard shape == expected else {
            throw UpscalerError.unexpectedModelOutput(
                "\(fileName) output shape \(shape.map { "\($0)" } ?? "missing"), expected \(expected) (×\(nativeScale))")
        }
        return model
    }

    public func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let format = CVPixelBufferGetPixelFormatType(src)
        guard format == kCVPixelFormatType_32BGRA else { throw UpscalerError.unsupportedPixelFormat(format) }
        return try lock.withLock { try upscaleLocked(src) }
    }

    // MARK: - Locked work

    private func upscaleLocked(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        let s = modelScale
        loadPlanes(src, width: w, height: h)

        let full: CVPixelBuffer
        if factor == s {
            full = try outputPool.buffer(width: w * s, height: h * s)
        } else {
            if let fr = fullRes, CVPixelBufferGetWidth(fr) == w * s, CVPixelBufferGetHeight(fr) == h * s {
                full = fr
            } else {
                full = try PixelBuffers.tryMake(width: w * s, height: h * s, format: kCVPixelFormatType_64RGBAHalf)
                fullRes = full
            }
        }

        let input = try inputArray()
        try PixelBuffers.withLocked(full, readOnly: false) { dst in
            for tile in TileGrid(width: w, height: h, tile: Self.tile, scale: s).tiles {
                fillInput(input, from: tile.readRect, width: w, height: h)
                let output = try runner.run(input)
                try copyOutput(output, crop: tile.cropInTile, to: dst, at: tile.writeRect.origin)
            }
        }
        if factor == s { return full }

        let dst = try outputPool.buffer(width: w * factor, height: h * factor)
        PixelBuffers.withLocked(full, readOnly: true) { from in
            PixelBuffers.withLocked(dst, readOnly: false) { to in
                var from = from, to = to
                PixelBuffers.check(vImageScale_ARGB16F(&from, &to, nil, vImage_Flags(kvImageHighQualityResampling)))
                Self.clampRGhA(to)  // Lanczos rings slightly outside [0, 1]
            }
        }
        return dst
    }

    private func inputArray() throws -> MLMultiArray {
        if let input { return input }
        let t = NSNumber(value: Self.tile)
        let array = try MLMultiArray(shape: [1, 3, t, t], dataType: .float16)
        input = array
        return array
    }

    /// BGRA 8-bit → fp16 planes R, G, B (0…1) in `planes`.
    private func loadPlanes(_ src: CVPixelBuffer, width w: Int, height h: Int) {
        let n = w * h
        if planes.count != 3 * n {
            planes = [Float16](repeating: 0, count: 3 * n)
            planes8 = [UInt8](repeating: 0, count: 4 * n)
        }
        planes8.withUnsafeMutableBufferPointer { p8 in
            func plane8(_ i: Int) -> vImage_Buffer {
                vImage_Buffer(data: p8.baseAddress! + i * n, height: vImagePixelCount(h),
                              width: vImagePixelCount(w), rowBytes: w)
            }
            // Staging planes 0, 1, 2 = R, G, B (contiguous); BGRA memory order is B, G, R, A.
            var r = plane8(0), g = plane8(1), b = plane8(2), a = plane8(3)
            PixelBuffers.withLocked(src, readOnly: true) { s in
                var s = s
                PixelBuffers.check(vImageConvert_ARGB8888toPlanar8(&s, &b, &g, &r, &a, vImage_Flags(kvImageNoFlags)))
            }
            planes.withUnsafeMutableBufferPointer { pf in
                // R, G, B staging planes are contiguous: convert them as one 3·h-row image.
                var src8 = vImage_Buffer(data: p8.baseAddress!, height: vImagePixelCount(3 * h),
                                         width: vImagePixelCount(w), rowBytes: w)
                var dst16 = vImage_Buffer(data: pf.baseAddress!, height: vImagePixelCount(3 * h),
                                          width: vImagePixelCount(w), rowBytes: w * 2)
                PixelBuffers.check(vImageConvert_Planar8toPlanar16F(&src8, &dst16, vImage_Flags(kvImageNoFlags)))
            }
        }
    }

    /// Copies the 256×256 `rect` of the source planes into `input`, replicating
    /// the last column/row where the rect extends past the image.
    private func fillInput(_ input: MLMultiArray, from rect: CGRect, width w: Int, height h: Int) {
        let t = Self.tile
        let rx = Int(rect.minX), ry = Int(rect.minY)
        let inside = min(t, w - rx)
        planes.withUnsafeBufferPointer { pf in
            input.withUnsafeMutableBytes { raw, strides in
                let dst = raw.baseAddress!.assumingMemoryBound(to: Float16.self)
                for c in 0..<3 {
                    let plane = pf.baseAddress! + c * w * h
                    for ty in 0..<t {
                        let srcRow = plane + min(ry + ty, h - 1) * w
                        let dstRow = dst + c * strides[1] + ty * strides[2]
                        if strides[3] == 1 {
                            dstRow.update(from: srcRow + rx, count: inside)
                            if inside < t { (dstRow + inside).update(repeating: srcRow[w - 1], count: t - inside) }
                        } else {
                            for tx in 0..<t { dstRow[tx * strides[3]] = srcRow[min(rx + tx, w - 1)] }
                        }
                    }
                }
            }
        }
    }

    /// Writes `crop` of the model output into `dst` (RGhA) at `origin`, clamped to [0, 1], alpha 1.
    private func copyOutput(_ output: MLMultiArray, crop: CGRect, to dst: vImage_Buffer, at origin: CGPoint) throws {
        let side = Self.tile * modelScale
        guard output.dataType == .float16, output.shape.map(\.intValue) == [1, 3, side, side] else {
            throw UpscalerError.unexpectedModelOutput("\(output.dataType.rawValue) \(output.shape)")
        }
        let strides = output.strides.map(\.intValue)
        let cx = Int(crop.minX), cy = Int(crop.minY), cw = Int(crop.width), ch = Int(crop.height)
        let ox = Int(origin.x), oy = Int(origin.y)
        output.withUnsafeBytes { raw in
            let src = raw.baseAddress!.assumingMemoryBound(to: Float16.self)
            for row in 0..<ch {
                let base = src + (cy + row) * strides[2] + cx * strides[3]
                let r = base, g = base + strides[1], b = base + 2 * strides[1]
                let out = (dst.data + (oy + row) * dst.rowBytes).assumingMemoryBound(to: Float16.self) + ox * 4
                let sx = strides[3]
                for x in 0..<cw {
                    out[4 * x] = Self.clamp01(r[x * sx])
                    out[4 * x + 1] = Self.clamp01(g[x * sx])
                    out[4 * x + 2] = Self.clamp01(b[x * sx])
                    out[4 * x + 3] = 1
                }
            }
        }
    }

    @inline(__always)
    private static func clamp01(_ v: Float16) -> Float16 {
        v > 0 ? (v < 1 ? v : 1) : 0  // NaN → 0
    }

    private static func clampRGhA(_ buffer: vImage_Buffer) {
        let count = Int(buffer.width) * 4
        for y in 0..<Int(buffer.height) {
            let row = (buffer.data + y * buffer.rowBytes).assumingMemoryBound(to: Float16.self)
            for i in 0..<count { row[i] = clamp01(row[i]) }
        }
    }
}

/// Runs a Core ML model, writing into a reused IOSurface-backed output array.
final class CoreMLTileRunner: TileRunner, @unchecked Sendable {
    private let model: MLModel
    private let options = MLPredictionOptions()

    /// `outputSide` is the model's output tile side (256·native scale).
    init(model: MLModel, outputSide side: Int) throws {
        self.model = model
        let backing = try PixelBuffers.tryMake(width: side, height: 3 * side, format: kCVPixelFormatType_OneComponent16Half)
        options.outputBackings = ["output": MLMultiArray(pixelBuffer: backing, shape: [1, 3, side, side] as [NSNumber])]
    }

    func run(_ tile: MLMultiArray) throws -> MLMultiArray {
        let features = try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: tile)])
        let result = try model.prediction(from: features, options: options)
        guard let output = result.featureValue(for: "output")?.multiArrayValue else {
            throw UpscalerError.unexpectedModelOutput("missing 'output'")
        }
        return output
    }
}
