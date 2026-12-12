import CoreML
import CoreVideo
import Foundation

/// Runs the model on one tile: `[1,3,256,256]` fp16 RGB 0…1 in,
/// `[1,3,256·s,256·s]` out for a ×s model. Injectable so tests can fake the model.
public protocol TileRunner: Sendable {
    func run(_ tile: MLMultiArray) throws -> MLMultiArray
}

/// Turns a decoded frame into the engine's internal format.
/// Input: 8-bit BGRA. Output: IOSurface-backed `64RGBAHalf` of size `src·factor`.
public protocol FrameUpscaler: Sendable {
    var factor: Int { get }
    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer
}

public enum UpscalerError: Error, CustomStringConvertible {
    case unsupportedPixelFormat(OSType)
    case pixelBuffer(CVReturn)
    case unexpectedModelOutput(String)
    case invalidCrop(width: Int, height: Int, source: (width: Int, height: Int))

    public var description: String {
        switch self {
        case let .unsupportedPixelFormat(format): "Unsupported input pixel format \(format) (expected 32BGRA)"
        case let .pixelBuffer(status): "Could not create pixel buffer (CVReturn \(status))"
        case let .unexpectedModelOutput(detail): "Unexpected model output: \(detail)"
        case let .invalidCrop(width, height, source):
            "Cannot crop \(source.width)x\(source.height) to \(width)x\(height)"
        }
    }
}

/// Factor-1 "upscaler": converts BGRA 8-bit to RGhA of the same size, for
/// exports that interpolate without scaling.
public final class PassthroughUpscaler: FrameUpscaler, @unchecked Sendable {
    public let factor = 1
    private let lock = NSLock()
    private let pool = PixelBufferPool(format: kCVPixelFormatType_64RGBAHalf)

    public init() {}

    public func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let format = CVPixelBufferGetPixelFormatType(src)
        guard format == kCVPixelFormatType_32BGRA else { throw UpscalerError.unsupportedPixelFormat(format) }
        return try lock.withLock {
            let dst = try pool.buffer(width: CVPixelBufferGetWidth(src), height: CVPixelBufferGetHeight(src))
            PixelBuffers.convertBGRA8ToRGhA(src, into: dst)
            return dst
        }
    }
}
