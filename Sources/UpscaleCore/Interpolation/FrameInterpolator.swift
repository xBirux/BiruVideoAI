import CoreVideo
import Foundation

/// Synthesises frames between two consecutive unique frames.
/// Input and output buffers are IOSurface-backed `64RGBAHalf` ('RGhA').
public protocol FrameInterpolator: Sendable {
    /// One output buffer per phase, in order. Phases are in (0, 1): 0 is `a`, 1 is `b`.
    /// `sequential` tells the implementation that `a` is the previous call's `b`.
    func interpolate(_ a: CVPixelBuffer, _ b: CVPixelBuffer, phases: [Float], sequential: Bool) async throws -> [CVPixelBuffer]
}

public enum InterpolatorError: Error, CustomStringConvertible {
    /// ML frame-rate conversion is not available on this Mac (or at this size).
    case unsupported
    /// An input buffer's size differs from the size the interpolator was configured for.
    case sizeMismatch(expected: (width: Int, height: Int), got: (width: Int, height: Int))
    /// A phase outside the open interval (0, 1).
    case invalidPhase(Float)
    case pixelBuffer(CVReturn)
    /// VideoToolbox rejected the frames or parameters.
    case invalidInput(String)
    /// The interpolator was closed.
    case closed
    /// VideoToolbox reported an error.
    case processing(any Error)

    public var description: String {
        switch self {
        case .unsupported: "ML frame interpolation is not supported on this Mac"
        case let .sizeMismatch(expected, got):
            "Frame size \(got.width)x\(got.height) does not match interpolator size \(expected.width)x\(expected.height)"
        case let .invalidPhase(phase): "Interpolation phase \(phase) is outside (0, 1)"
        case let .pixelBuffer(status): "Could not create pixel buffer (CVReturn \(status))"
        case let .invalidInput(detail): "Invalid interpolation input: \(detail)"
        case .closed: "The frame interpolator was closed"
        case let .processing(error): "Frame interpolation failed: \(error.localizedDescription)"
        }
    }
}
