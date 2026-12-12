import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Runs blocking work (AVFoundation reads, Core ML) on its own serial queue so
/// it never ties up the cooperative thread pool: a decoder blocked waiting for
/// its buffers to be released must not starve the stages that release them.
/// Each work item (one frame) drains its own autorelease pool, so objects the
/// frameworks autorelease never pile up over an hours-long export.
struct BlockingQueue: Sendable {
    private let queue: DispatchQueue

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated, autoreleaseFrequency: .workItem)
    }

    func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try body() }) }
        }
    }
}

/// A frame moving between stages. `pixels` is BGRA after decoding and RGhA
/// after upscaling; `nil` for duplicates (they reuse the last unique frame).
struct StageFrame: @unchecked Sendable {
    let source: SourceFrame
    let duration: CMTime
    let pixels: CVPixelBuffer?
}

/// Moves a non-`Sendable` value into a stage task that becomes its only user
/// (AV readers/outputs), or that only calls its thread-safe API (the writer's
/// `status`/`error`).
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// First error raised by a side task (audio), checked by the others so a
/// failure there cannot leave the video stage waiting on the writer forever.
final class AbortSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var error: (any Error)?

    func fail(_ error: any Error) {
        lock.withLock { if self.error == nil { self.error = error } }
    }

    func check() throws {
        if let error = lock.withLock({ self.error }) { throw error }
    }
}
