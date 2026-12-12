import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Export progress, reported at most ~10 times per second.
public struct ExportProgress: Equatable, Sendable {
    /// Last written output PTS / input duration, in 0…1.
    public let fraction: Double
    /// Output frames written per wall-clock second (≈2 s moving average).
    public let framesPerSecond: Double
    /// Estimated time left (`nil` until something has been written).
    public let remaining: Duration?

    public init(fraction: Double, framesPerSecond: Double, remaining: Duration?) {
        self.fraction = fraction
        self.framesPerSecond = framesPerSecond
        self.remaining = remaining
    }
}

public enum PipelineError: Error, LocalizedError, CustomStringConvertible {
    case alreadyRunning
    case noVideoTrack
    case noFrames
    case upscalerFactor(expected: Int, got: Int)
    case frameSize(expected: (width: Int, height: Int), got: (width: Int, height: Int))
    /// The decoder delivers frames of another size than the track declares.
    case decodedSize(expected: (width: Int, height: Int), got: (width: Int, height: Int))
    case timing(String)
    case reading(String)
    case writing(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning: "La exportación ya está en marcha."
        case .noVideoTrack: "El archivo no contiene pista de vídeo."
        case .noFrames: "El vídeo no contiene fotogramas."
        case .reading(let detail): "No se pudo leer el vídeo: \(detail)"
        case .writing(let detail): "No se pudo escribir el archivo: \(detail)"
        case let .decodedSize(expected, got):
            "Los fotogramas del vídeo miden \(got.width)×\(got.height) al decodificarlos, pero la pista declara "
                + "\(expected.width)×\(expected.height). Este vídeo no se puede procesar; conviértelo a MP4 y vuelve a intentarlo."
        case .upscalerFactor, .frameSize, .timing: "Error interno de exportación: \(description)"
        }
    }

    public var description: String {
        switch self {
        case .alreadyRunning: "export already running"
        case .noVideoTrack: "no video track"
        case .noFrames: "no video frames"
        case let .upscalerFactor(expected, got): "upscaler factor \(got), settings need \(expected)"
        case let .frameSize(expected, got):
            "frame \(got.width)x\(got.height) smaller than output \(expected.width)x\(expected.height)"
        case let .decodedSize(expected, got):
            "decoded frame \(got.width)x\(got.height), track declares \(expected.width)x\(expected.height)"
        case let .timing(detail): "timing: \(detail)"
        case let .reading(detail): "reading: \(detail)"
        case let .writing(detail): "writing: \(detail)"
        }
    }
}

/// Streams one export: AVAssetReader (BGRA) → FrameAnalyzer → upscaler (unique
/// frames only) → FrameScheduler → frame interpolator → BGRA → AVAssetWriter,
/// with every audio track copied alongside (languages kept, one alternate group
/// so players play one at a time) and the container metadata copied.
///
/// Stages run as concurrent tasks joined by bounded channels (capacity 3):
/// decode + analyse → upscale → schedule / interpolate / encode (the caller's
/// task). Each audio track is copied by its own task with its own reader, so the
/// writer can interleave audio and video. The file is written to
/// `<name>.partial.<ext>` next to the destination and moved there on success;
/// on error or cancellation it is deleted.
public actor VideoPipeline {
    public let input: InputInfo
    public let settings: ExportSettings
    public let destination: URL
    private let upscaler: (any FrameUpscaler)?
    private let interpolator: (any FrameInterpolator)?
    private var isRunning = false
    /// Tests only: re-encode every audio track as if the container rejected it.
    private var audioPassthrough = true
    /// Tests only: `false` makes every audio track fail to convert.
    private var audioConversion = true

    /// Non-fatal notices from the last `run` (Spanish, for the UI), e.g. an
    /// audio track that could not be converted and was left out.
    public private(set) var warnings: [String] = []

    static let skippedAudioWarning = "Se omitió una pista de audio que no se pudo convertir."

    /// Frames buffered between two stages.
    static let channelCapacity = 3

    /// `upscaler` / `interpolator` default to the real engines (Core ML model or
    /// passthrough for scale `.off`; Apple ML frame interpolation).
    public init(input: InputInfo, settings: ExportSettings, destination: URL,
                upscaler: (any FrameUpscaler)? = nil, interpolator: (any FrameInterpolator)? = nil) {
        self.input = input
        self.settings = settings
        self.destination = destination
        self.upscaler = upscaler
        self.interpolator = interpolator
    }

    /// Tests only: take the AAC re-encode path for every audio track.
    func forceAudioReencode() { audioPassthrough = false }

    /// Tests only: as if no audio track could be decoded for the AAC fallback.
    func simulateUnconvertibleAudio() {
        audioPassthrough = false
        audioConversion = false
    }

    /// `<name>.partial.<ext>` in the destination folder.
    public nonisolated var temporaryURL: URL {
        let name = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension
        return destination.deletingLastPathComponent()
            .appendingPathComponent(ext.isEmpty ? "\(name).partial" : "\(name).partial.\(ext)")
    }

    /// Runs the export and returns `destination`. Honours `Task` cancellation
    /// (throws `CancellationError`); on any failure nothing is left behind and
    /// an existing file at `destination` is untouched.
    public func run(progress: @Sendable (ExportProgress) -> Void) async throws -> URL {
        guard !isRunning else { throw PipelineError.alreadyRunning }
        isRunning = true
        defer { isRunning = false }

        let fm = FileManager.default
        let temp = temporaryURL
        warnings = []
        do {
            try Task.checkCancellation()
            let plan = try settings.plan(for: input)
            try? fm.removeItem(at: temp)
            let skippedAudio = try await Self.export(
                input: input, settings: settings, plan: plan, fileType: Self.fileType(for: destination), to: temp,
                upscaler: upscaler, interpolator: interpolator,
                audio: AudioOptions(passthrough: audioPassthrough, conversion: audioConversion), progress: progress)
            try Task.checkCancellation()
            if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
                _ = try fm.replaceItemAt(destination, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: destination)
            }
            if skippedAudio > 0 {
                warnings = [skippedAudio == 1 ? Self.skippedAudioWarning
                    : "Se omitieron \(skippedAudio) pistas de audio que no se pudieron convertir."]
            }
            return destination
        } catch {
            try? fm.removeItem(at: temp)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    static func fileType(for url: URL) -> AVFileType {
        url.pathExtension.lowercased() == "mov" ? .mov : .mp4
    }

    // MARK: - Export (nonisolated: pixel buffers and AV objects stay in this task)

    /// Returns the number of audio tracks left out (they could not be converted).
    private static func export(input: InputInfo, settings: ExportSettings, plan: OutputPlan, fileType: AVFileType,
                               to url: URL, upscaler injectedUpscaler: (any FrameUpscaler)?,
                               interpolator injectedInterpolator: (any FrameInterpolator)?, audio: AudioOptions,
                               progress: (ExportProgress) -> Void) async throws -> Int {
        let asset = AVURLAsset(url: input.url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw PipelineError.noVideoTrack
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let upscaler = try injectedUpscaler ?? defaultUpscaler(settings)
        guard upscaler.factor == settings.scale.rawValue else {
            throw PipelineError.upscalerFactor(expected: settings.scale.rawValue, got: upscaler.factor)
        }

        // The plan's output frame duration is the single source of truth.
        let scheduler = FrameScheduler(target: settings.frameRate,
                                       outputFrameDuration: settings.frameRate == .original ? nil : plan.frameDuration,
                                       dedupe: settings.dedupe)

        // Frames after the upscaler are coded size·factor (≥ the even-rounded output size).
        let upscaledSize = (width: input.width * upscaler.factor, height: input.height * upscaler.factor)
        var ownedInterpolator: AppleFrameInterpolator?
        var interpolator = injectedInterpolator
        if scheduler.outputFrameDuration != nil, interpolator == nil {
            let apple = try AppleFrameInterpolator(width: upscaledSize.width, height: upscaledSize.height)
            ownedInterpolator = apple
            interpolator = apple
        }

        let reader = try AVAssetReader(asset: asset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw PipelineError.reading("cannot decode the video track") }
        reader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let videoInput = AVAssetWriterInput(mediaType: .video,
                                            outputSettings: videoSettings(plan: plan, codec: settings.codec))
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = input.transform
        let sourceTimeScale = try await videoTrack.load(.naturalTimeScale)
        if let timescale = mediaTimeScale(source: sourceTimeScale, output: scheduler.outputFrameDuration) {
            videoInput.mediaTimeScale = timescale
        }
        guard writer.canAdd(videoInput) else { throw PipelineError.writing("video settings rejected") }
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: plan.width,
            kCVPixelBufferHeightKey as String: plan.height,
        ])

        var audioJobs: [AudioJob] = []
        var skippedAudio = 0
        for track in audioTracks {
            if let job = try await AudioJob.make(track: track, asset: asset, writer: writer, options: audio) {
                audioJobs.append(job)
            } else {
                skippedAudio += 1
            }
        }
        AudioJob.group(audioJobs, writer: writer)
        // Container metadata (creation date, location, …): phone videos keep their date.
        writer.metadata = try await asset.load(.metadata)

        do {
            guard reader.startReading() else { throw PipelineError.reading(describe(reader.error)) }
            for job in audioJobs where !job.reader.startReading() {
                throw PipelineError.reading(describe(job.reader.error))
            }
            guard writer.startWriting() else { throw PipelineError.writing(describe(writer.error)) }
            writer.startSession(atSourceTime: .zero)

            let sink = VideoSink(writer: writer, input: videoInput, adaptor: adaptor, plan: plan,
                                 duration: input.duration)
            let endPTS = try await stream(
                reader: Unchecked(reader), output: Unchecked(videoOutput), audio: audioJobs.map(Unchecked.init),
                writer: Unchecked(writer), upscaler: upscaler, scheduler: scheduler, interpolator: interpolator,
                fallbackFrameDuration: input.frameDuration, codedSize: (input.width, input.height),
                assetDuration: input.duration, sink: sink,
                progress: progress)
            try Task.checkCancellation()
            writer.endSession(atSourceTime: endPTS)
            await writer.finishWriting()
            guard writer.status == .completed else { throw PipelineError.writing(describe(writer.error)) }
            sink.reportFinished(progress)
            await ownedInterpolator?.close()
            return skippedAudio
        } catch {
            reader.cancelReading()
            for job in audioJobs { job.reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
            await ownedInterpolator?.close()
            throw error
        }
    }

    /// Runs the stages; returns the end time of the video (for `endSession`).
    private static func stream(reader: Unchecked<AVAssetReader>, output: Unchecked<AVAssetReaderTrackOutput>,
                               audio: [Unchecked<AudioJob>], writer: Unchecked<AVAssetWriter>,
                               upscaler: any FrameUpscaler, scheduler: FrameScheduler,
                               interpolator: (any FrameInterpolator)?, fallbackFrameDuration: CMTime,
                               codedSize: (width: Int, height: Int), assetDuration: CMTime, sink: VideoSink,
                               progress: (ExportProgress) -> Void) async throws -> CMTime {
        let decoded = BoundedChannel<StageFrame>(capacity: channelCapacity)
        let upscaled = BoundedChannel<StageFrame>(capacity: channelCapacity)
        let abort = sink.abort
        let dedupe = scheduler.dedupe
        return try await withThrowingTaskGroup(of: Void.self) { group in
            defer {
                decoded.close(throwing: CancellationError())
                upscaled.close(throwing: CancellationError())
            }
            group.addTask {
                try await decodeStage(reader: reader, output: output, dedupe: dedupe,
                                      fallbackDuration: fallbackFrameDuration, codedSize: codedSize, into: decoded)
            }
            group.addTask {
                try await upscaleStage(from: decoded, into: upscaled, upscaler: upscaler)
            }
            for job in audio {
                group.addTask { try await copyAudio(job, writer: writer, abort: abort) }
            }
            var scheduler = scheduler
            let end = try await writeStage(from: upscaled, scheduler: &scheduler, interpolator: interpolator,
                                           assetDuration: assetDuration, sink: sink, progress: progress)
            try await group.waitForAll()
            return end
        }
    }

    // MARK: Stage 1: decode + analyse

    private static func decodeStage(reader: Unchecked<AVAssetReader>, output: Unchecked<AVAssetReaderTrackOutput>,
                                    dedupe: Bool, fallbackDuration: CMTime, codedSize: (width: Int, height: Int),
                                    into channel: BoundedChannel<StageFrame>) async throws {
        do {
            let decoder = Decoder(output: output.value, dedupe: dedupe, fallbackDuration: fallbackDuration,
                                  codedSize: codedSize)
            let queue = BlockingQueue(label: "VideoPipeline.decode")
            while let frame = try await queue.run({ try decoder.next() }) {
                try Task.checkCancellation()
                try await channel.send(frame)
            }
            if reader.value.status == .failed { throw PipelineError.reading(describe(reader.value.error)) }
            channel.finish()
        } catch {
            channel.close(throwing: error)
            throw error
        }
    }

    // MARK: Stage 2: upscale

    private static func upscaleStage(from input: BoundedChannel<StageFrame>, into output: BoundedChannel<StageFrame>,
                                     upscaler: any FrameUpscaler) async throws {
        do {
            let queue = BlockingQueue(label: "VideoPipeline.upscale")
            while let frame = try await input.receive() {
                try Task.checkCancellation()
                let upscaled = try await queue.run {
                    StageFrame(source: frame.source, duration: frame.duration,
                               pixels: try frame.pixels.map { try upscaler.upscale($0) })
                }
                try await output.send(upscaled)
            }
            output.finish()
        } catch {
            output.close(throwing: error)
            input.close(throwing: error)
            throw error
        }
    }

    // MARK: Stage 3: schedule, interpolate, encode (caller's task)

    private static func writeStage(from frames: BoundedChannel<StageFrame>, scheduler: inout FrameScheduler,
                                   interpolator: (any FrameInterpolator)?, assetDuration: CMTime,
                                   sink: VideoSink, progress: (ExportProgress) -> Void) async throws -> CMTime {
        // Upscaled unique frames the scheduler may still reference, by source index.
        var store: [Int: CVPixelBuffer] = [:]
        // `to` of the previous interpolation call (for `sequential`).
        var previousTo: Int?

        func emit(_ outputs: [OutputFrame]) async throws {
            var i = 0
            while i < outputs.count {
                try Task.checkCancellation()
                try sink.abort.check()
                switch outputs[i] {
                case let .copy(index, pts):
                    guard let frame = store[index] else { throw PipelineError.timing("frame \(index) was evicted") }
                    try await sink.write(frame, sourceIndex: index, pts: pts, progress: progress)
                    i += 1
                case let .interpolate(from, to, _, _):
                    // Consecutive entries of one (from, to) pair go in one call.
                    var phases: [Float] = [], times: [CMTime] = []
                    while i < outputs.count, case let .interpolate(f, t, phase, pts) = outputs[i], f == from, t == to {
                        phases.append(phase)
                        times.append(pts)
                        i += 1
                    }
                    guard let interpolator else { throw PipelineError.timing("no interpolator") }
                    guard let a = store[from], let b = store[to] else {
                        throw PipelineError.timing("frames \(from)→\(to) not available")
                    }
                    let made = try await interpolator.interpolate(a, b, phases: phases, sequential: previousTo == from)
                    previousTo = to
                    guard made.count == phases.count else {
                        throw PipelineError.timing("interpolator returned \(made.count) of \(phases.count) frames")
                    }
                    for (frame, pts) in zip(made, times) {
                        try Task.checkCancellation()
                        try await sink.write(frame, sourceIndex: nil, pts: pts, progress: progress)
                    }
                }
            }
        }

        var lastEnd: CMTime?
        while let frame = try await frames.receive() {
            try Task.checkCancellation()
            try sink.abort.check()
            // Push every frame (duplicates included): the scheduler's long-hold rule needs their PTS.
            if let pixels = frame.pixels { store[frame.source.index] = pixels }
            try await emit(scheduler.push(frame.source))
            if frame.pixels != nil {
                // This frame is now the scheduler's last unique one; nothing older is referenced again.
                store = store.filter { $0.key >= frame.source.index }
            }
            lastEnd = frame.source.pts + frame.duration
        }
        guard let lastEnd else { throw PipelineError.noFrames }
        let end = assetDuration.isNumeric ? max(lastEnd, assetDuration) : lastEnd
        try await emit(scheduler.finish(endPTS: end))
        sink.input.markAsFinished()
        return end
    }

    // MARK: Audio

    private static func copyAudio(_ job: Unchecked<AudioJob>, writer: Unchecked<AVAssetWriter>,
                                  abort: AbortSignal) async throws {
        let queue = BlockingQueue(label: "VideoPipeline.audio")
        let output = Unchecked(job.value.output)
        let job = job.value
        do {
            while true {
                try await waitUntilReady(job.input, writer: writer.value, abort: abort)
                guard let sample = try await queue.run({ Unchecked(output.value.copyNextSampleBuffer()) }).value else {
                    break
                }
                guard job.input.append(sample) else { throw PipelineError.writing(describe(writer.value.error)) }
            }
            if job.reader.status == .failed { throw PipelineError.reading(describe(job.reader.error)) }
            job.input.markAsFinished()
        } catch {
            abort.fail(error)
            throw error
        }
    }

    // MARK: Helpers

    /// Suspends until `input` accepts data. The writer interleaves tracks, so
    /// one input waits while the others catch up.
    static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter, abort: AbortSignal) async throws {
        while !input.isReadyForMoreMediaData {
            try abort.check()
            if writer.status == .failed || writer.status == .cancelled {
                throw PipelineError.writing(describe(writer.error))
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    /// A track timescale that represents every output PTS exactly: output times
    /// are `first source PTS + k·step`, so lcm(source, step) timescales.
    static func mediaTimeScale(source: CMTimeScale, output step: CMTime?) -> CMTimeScale? {
        func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? a : gcd(b, a % b) }
        let output = step.map { Int64($0.timescale) } ?? 0
        let candidates = [Int64(source), output].filter { $0 > 0 }
        guard let first = candidates.first else { return nil }
        let lcm = candidates.dropFirst().reduce(first) { $0 / gcd($0, $1) * $1 }
        return lcm <= Int64(Int32.max) ? CMTimeScale(lcm) : CMTimeScale(output > 0 ? output : first)
    }

    static func defaultUpscaler(_ settings: ExportSettings) throws -> any FrameUpscaler {
        switch settings.scale {
        case .off: PassthroughUpscaler()
        case .x2, .x4: try CoreMLUpscaler(model: settings.model, outputScale: settings.scale.rawValue)
        }
    }

    static func videoSettings(plan: OutputPlan, codec: Codec) -> [String: Any] {
        var settings = baseVideoSettings(plan: plan, codec: codec)
        // Non-square pixels / clean aperture: players show the source's shape.
        if let par = plan.pixelAspectRatio {
            settings[AVVideoPixelAspectRatioKey] = [
                AVVideoPixelAspectRatioHorizontalSpacingKey: par.horizontal,
                AVVideoPixelAspectRatioVerticalSpacingKey: par.vertical,
            ]
        }
        if let aperture = plan.cleanAperture {
            settings[AVVideoCleanApertureKey] = [
                AVVideoCleanApertureWidthKey: aperture.width,
                AVVideoCleanApertureHeightKey: aperture.height,
                AVVideoCleanApertureHorizontalOffsetKey: aperture.horizontalOffset,
                AVVideoCleanApertureVerticalOffsetKey: aperture.verticalOffset,
            ]
        }
        return settings
    }

    private static func baseVideoSettings(plan: OutputPlan, codec: Codec) -> [String: Any] {
        let seconds = plan.frameDuration.seconds
        let fps = seconds > 0 ? 1 / seconds : 30
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitrate,
            AVVideoExpectedSourceFrameRateKey: max(1, Int(fps.rounded())),
            AVVideoProfileLevelKey: codec == .h264
                ? AVVideoProfileLevelH264HighAutoLevel
                : kVTProfileLevel_HEVC_Main_AutoLevel as String,
        ]
        return [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    static func describe(_ error: (any Error)?) -> String {
        error.map { $0.localizedDescription } ?? "error desconocido"
    }
}

// MARK: - Support types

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

/// Reads and classifies source frames; only used on its stage's `BlockingQueue`.
final class Decoder: @unchecked Sendable {
    private let output: AVAssetReaderTrackOutput
    private let dedupe: Bool
    private let fallbackDuration: CMTime
    private let codedSize: (width: Int, height: Int)
    private var analyzer = FrameAnalyzer()
    private var index = 0

    init(output: AVAssetReaderTrackOutput, dedupe: Bool, fallbackDuration: CMTime,
         codedSize: (width: Int, height: Int)) {
        self.output = output
        self.dedupe = dedupe
        self.fallbackDuration = fallbackDuration
        self.codedSize = codedSize
    }

    /// The next decoded frame, or `nil` at the end of the track.
    func next() throws -> StageFrame? {
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isNumeric else { throw PipelineError.reading("frame \(index) has no timestamp") }
            if index == 0 {
                // The plan and the upscaler/interpolator sizes come from the coded size.
                let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
                guard (w, h) == codedSize else { throw PipelineError.decodedSize(expected: codedSize, got: (w, h)) }
            }
            var duration = CMSampleBufferGetDuration(sample)
            if !(duration.isNumeric && duration > .zero) { duration = fallbackDuration }
            let kind = analyzer.classify(pixels)
            // Same rule as the scheduler: duplicates reuse the previous upscaled frame.
            let needsUpscale = !dedupe || kind != .duplicate || index == 0
            defer { index += 1 }
            return StageFrame(source: SourceFrame(index: index, pts: pts, kind: kind),
                              duration: duration, pixels: needsUpscale ? pixels : nil)
        }
        return nil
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

/// Test hooks for the audio path.
struct AudioOptions: Sendable {
    /// Copy the compressed samples when the container accepts them.
    var passthrough = true
    /// `false` (tests only): as if the AAC fallback could not decode the track.
    var conversion = true
}

/// One audio track: its own reader (so tracks never block each other on the
/// read side) and writer input. Passthrough when the container accepts the
/// format, otherwise AAC 256 kbps. The track's language and enabled state are
/// carried to the output.
struct AudioJob {
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    let input: AVAssetWriterInput
    /// The source track is enabled (plays by default).
    let isEnabled: Bool

    /// `nil` when the track can be neither copied nor converted (left out).
    static func make(track: AVAssetTrack, asset: AVAsset, writer: AVAssetWriter,
                     options: AudioOptions = AudioOptions()) async throws -> AudioJob? {
        let (formats, language, languageTag, isEnabled) = try await track.load(
            .formatDescriptions, .languageCode, .extendedLanguageTag, .isEnabled)
        let hint = formats.first
        let reader = try AVAssetReader(asset: asset)

        func add(_ output: AVAssetReaderTrackOutput, _ input: AVAssetWriterInput) -> AudioJob {
            output.alwaysCopiesSampleData = false
            reader.add(output)
            input.expectsMediaDataInRealTime = false
            if let language { input.languageCode = language }
            if let languageTag { input.extendedLanguageTag = languageTag }
            writer.add(input)
            return AudioJob(reader: reader, output: output, input: input, isEnabled: isEnabled)
        }

        if options.passthrough, let hint {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            if writer.canAdd(input), reader.canAdd(output) {
                return add(output, input)
            }
        }

        // The container rejects the format: decode to PCM and encode AAC.
        let asbd = hint.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sourceRate = asbd?.mSampleRate ?? 0
        let rate = sourceRate > 0 ? min(sourceRate, 48_000) : 48_000
        let channels = min(max(Int(asbd?.mChannelsPerFrame ?? 2), 1), 2)
        // AAC-LC carries at most 6 bits per sample per channel.
        let bitrate = min(ExportSettings.audioBitrate, Int(rate) * 6 * channels)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitrate,
        ])
        // The reader cannot decode it (or the writer cannot take AAC): leave it out.
        guard options.conversion, reader.canAdd(output), writer.canAdd(input) else { return nil }
        return add(output, input)
    }

    /// Puts several audio tracks in one alternate group so players play one at
    /// a time: the default is the source's first enabled track; the others are
    /// written disabled.
    static func group(_ jobs: [AudioJob], writer: AVAssetWriter) {
        guard jobs.count > 1 else { return }
        let primary = jobs.firstIndex(where: \.isEnabled) ?? 0
        for (i, job) in jobs.enumerated() { job.input.marksOutputTrackAsEnabled = i == primary }
        let group = AVAssetWriterInputGroup(inputs: jobs.map(\.input), defaultInput: jobs[primary].input)
        if writer.canAdd(group) { writer.add(group) }
    }
}

/// The video end of the writer: RGhA → BGRA (cropped to the output size) into
/// pooled buffers, appends at the given PTS, and reports progress.
final class VideoSink {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let abort = AbortSignal()
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let plan: OutputPlan
    private let duration: Double
    private let pool = PixelBufferPool(format: kCVPixelFormatType_32BGRA)
    /// Last converted unique frame, reused while the scheduler holds it.
    private var cached: (sourceIndex: Int, buffer: CVPixelBuffer)?

    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant
    private var lastReport: ContinuousClock.Instant?
    private var samples: [(time: ContinuousClock.Instant, frames: Int)] = []
    private var framesWritten = 0
    private var lastPTS = CMTime.zero

    static let reportInterval = Duration.milliseconds(100)
    static let rateWindow = Duration.seconds(2)

    init(writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor,
         plan: OutputPlan, duration: CMTime) {
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.plan = plan
        self.duration = duration.seconds
        start = clock.now
    }

    /// Writes one output frame. `sourceIndex` identifies an upscaled source
    /// frame (repeated copies reuse its conversion); `nil` for interpolated ones.
    func write(_ frame: CVPixelBuffer, sourceIndex: Int?, pts: CMTime,
               progress: (ExportProgress) -> Void) async throws {
        let bgra: CVPixelBuffer
        if let sourceIndex, let cached, cached.sourceIndex == sourceIndex {
            bgra = cached.buffer
        } else {
            let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
            guard w >= plan.width, h >= plan.height else {
                throw PipelineError.frameSize(expected: (plan.width, plan.height), got: (w, h))
            }
            bgra = try pool.buffer(width: plan.width, height: plan.height)
            try PixelBuffers.convertToBGRA8(frame, into: bgra)
            Self.tagRec709(bgra)
            cached = sourceIndex.map { ($0, bgra) }
        }
        try await VideoPipeline.waitUntilReady(input, writer: writer, abort: abort)
        guard adaptor.append(bgra, withPresentationTime: pts) else {
            throw PipelineError.writing(VideoPipeline.describe(writer.error))
        }
        framesWritten += 1
        lastPTS = pts

        let now = clock.now
        if lastReport.map({ now - $0 >= Self.reportInterval }) ?? true {
            lastReport = now
            progress(makeProgress(now: now, fraction: fraction))
        }
    }

    func reportFinished(_ progress: (ExportProgress) -> Void) {
        let p = makeProgress(now: clock.now, fraction: 1)
        progress(ExportProgress(fraction: 1, framesPerSecond: p.framesPerSecond, remaining: .zero))
    }

    private var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(lastPTS.seconds / duration, 0), 1)
    }

    private func makeProgress(now: ContinuousClock.Instant, fraction: Double) -> ExportProgress {
        samples.append((now, framesWritten))
        while samples.count > 2, now - samples[1].time >= Self.rateWindow { samples.removeFirst() }
        let elapsed = Self.seconds(now - start)
        let window = Self.seconds(now - samples[0].time)
        let fps = window >= 0.25
            ? Double(framesWritten - samples[0].frames) / window
            : (elapsed > 0 ? Double(framesWritten) / elapsed : 0)
        let remaining: Duration? = fraction > 0 ? .seconds(elapsed * (1 - fraction) / fraction) : nil
        return ExportProgress(fraction: fraction, framesPerSecond: fps, remaining: remaining)
    }

    private static func seconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }

    private static func tagRec709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2,
                              .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                              .shouldPropagate)
    }
}
