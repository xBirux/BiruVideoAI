import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// ML frame interpolation with VideoToolbox's `VTFrameProcessor` +
/// `VTFrameRateConversionConfiguration` (quality prioritisation, default
/// revision). One processor session per instance, for one frame size.
///
/// Calls to `interpolate` are serialised by an async gate (the processor keeps
/// state between sequential submissions); the session ends on `close()` or
/// deinit. Not an actor: `CVPixelBuffer` is not `Sendable`, so an actor could
/// not satisfy the nonisolated protocol requirement. All mutable state
/// (`processor`, `isClosed`) is only touched while holding `gate`.
public final class AppleFrameInterpolator: FrameInterpolator, @unchecked Sendable {
    public let width: Int
    public let height: Int

    private let processor = VTFrameProcessor()
    private let destinationPool: CVPixelBufferPool
    private let gate = AsyncGate()
    private var isClosed = false

    /// Timescale for the synthetic presentation timestamps (source at 0 s,
    /// next frame at 1 s, outputs at `phase` s).
    private static let timescale: CMTimeScale = 1_000_000

    public init(width: Int, height: Int) throws {
        guard VTFrameRateConversionConfiguration.isSupported,
              let configuration = VTFrameRateConversionConfiguration(
                  frameWidth: width, frameHeight: height, usePrecomputedFlow: false,
                  qualityPrioritization: .quality,
                  revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw InterpolatorError.unsupported }

        var attributes: [String: Any] = configuration.destinationPixelBufferAttributes
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height
        if attributes[kCVPixelBufferPixelFormatTypeKey as String] == nil {
            attributes[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_64RGBAHalf
        }
        if attributes[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        }
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else { throw InterpolatorError.pixelBuffer(status) }

        do {
            try processor.startSession(configuration: configuration)
        } catch {
            throw InterpolatorError.processing(error)
        }
        self.width = width
        self.height = height
        self.destinationPool = pool
    }

    deinit {
        if !isClosed { processor.endSession() }  // no other references remain
    }

    /// Ends the processor session. Later `interpolate` calls throw `.closed`.
    public func close() async {
        await gate.acquire()
        defer { gate.release() }
        guard !isClosed else { return }
        isClosed = true
        processor.endSession()
    }

    public func interpolate(_ a: CVPixelBuffer, _ b: CVPixelBuffer, phases: [Float],
                            sequential: Bool) async throws -> [CVPixelBuffer] {
        try check(a)
        try check(b)
        if let bad = phases.first(where: { !($0 > 0 && $0 < 1) }) { throw InterpolatorError.invalidPhase(bad) }
        guard !phases.isEmpty else { return [] }

        await gate.acquire()
        defer { gate.release() }
        guard !isClosed else { throw InterpolatorError.closed }

        let destinations = try phases.map { _ in try makeDestination() }
        guard let source = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: .zero),
              let next = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: Self.time(1)) else {
            throw InterpolatorError.invalidInput("source frames rejected by VTFrameProcessorFrame")
        }
        let destinationFrames = try zip(destinations, phases).map { buffer, phase in
            guard let frame = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: Self.time(phase)) else {
                throw InterpolatorError.invalidInput("destination frame rejected by VTFrameProcessorFrame")
            }
            return frame
        }
        guard let parameters = VTFrameRateConversionParameters(
            sourceFrame: source, nextFrame: next, opticalFlow: nil,
            interpolationPhase: phases,
            submissionMode: sequential ? .sequential : .random,
            destinationFrames: destinationFrames)
        else { throw InterpolatorError.invalidInput("VTFrameRateConversionParameters rejected the frames") }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            processor.process(parameters: parameters) { _, error in
                if let error {
                    continuation.resume(throwing: InterpolatorError.processing(error))
                } else {
                    continuation.resume()
                }
            }
        }
        return destinations
    }

    // MARK: - Helpers

    private func check(_ buffer: CVPixelBuffer) throws {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w == width, h == height else {
            throw InterpolatorError.sizeMismatch(expected: (width, height), got: (w, h))
        }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_64RGBAHalf, CVPixelBufferGetIOSurface(buffer) != nil else {
            throw InterpolatorError.invalidInput("expected an IOSurface-backed 64RGBAHalf buffer, got format \(format)")
        }
    }

    private func makeDestination() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, destinationPool, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw InterpolatorError.pixelBuffer(status) }
        return buffer
    }

    private static func time(_ seconds: Float) -> CMTime {
        CMTime(value: CMTimeValue((Double(seconds) * Double(timescale)).rounded()), timescale: timescale)
    }
}

/// FIFO async mutex. `acquire` suspends (without blocking a thread) until the
/// gate is free; `release` hands it straight to the next waiter.
private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let granted = lock.withLock {
                if busy {
                    waiters.append(continuation)
                    return false
                }
                busy = true
                return true
            }
            if granted { continuation.resume() }
        }
    }

    func release() {
        let next: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiters.isEmpty {
                busy = false
                return nil
            }
            return waiters.removeFirst()  // ownership passes on; `busy` stays true
        }
        next?.resume()
    }
}
