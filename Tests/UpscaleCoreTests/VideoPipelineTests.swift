import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

/// Fast fake: nearest-neighbour ×2, BGRA 8-bit in, IOSurface RGhA out.
struct NearestX2Upscaler: FrameUpscaler {
    let factor = 2

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        let same = try PixelBuffers.tryMake(width: w, height: h, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.convertBGRA8ToRGhA(src, into: same)
        let dst = try PixelBuffers.tryMake(width: 2 * w, height: 2 * h, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.withLocked(same, readOnly: true) { s in
            PixelBuffers.withLocked(dst, readOnly: false) { d in
                for y in 0..<(2 * h) {
                    let sRow = (s.data + (y / 2) * s.rowBytes).assumingMemoryBound(to: UInt64.self)
                    let dRow = (d.data + y * d.rowBytes).assumingMemoryBound(to: UInt64.self)
                    for x in 0..<(2 * w) { dRow[x] = sRow[x / 2] }
                }
            }
        }
        return dst
    }
}

/// Counts the frames that go through the wrapped upscaler.
final class CountingUpscaler: FrameUpscaler, @unchecked Sendable {
    let inner: any FrameUpscaler
    private let lock = NSLock()
    private var calls = 0

    init(_ inner: any FrameUpscaler) { self.inner = inner }
    var factor: Int { inner.factor }
    var count: Int { lock.withLock { calls } }

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        lock.withLock { calls += 1 }
        return try inner.upscale(src)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// What the tests measure on an exported file.
struct OutputFacts {
    let width: Int
    let height: Int
    let videoFrames: Int
    /// Presentation times of the video frames, sorted.
    let framePTS: [CMTime]
    let videoDuration: Double
    let transform: CGAffineTransform
    let audioTracks: Int
    let audioDurations: [Double]

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, range, transform) = try await video.load(.naturalSize, .timeRange, .preferredTransform)
        width = Int(size.width)
        height = Int(size.height)
        videoDuration = range.duration.seconds
        self.transform = transform

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        // Blocking reads stay off the cooperative pool (like the pipeline's
        // stages): with every pool thread parked in `copyNextSampleBuffer`, the
        // exports running in parallel tests could never drain their readers,
        // and AVFoundation's shared reader queues deadlocked the whole suite.
        let unchecked = Unchecked(output)
        let pts = try await BlockingQueue(label: "OutputFacts.read").run {
            var pts: [CMTime] = []
            while let sample = unchecked.value.copyNextSampleBuffer() {
                // Skip marker buffers (no media) that passthrough reads can return.
                if CMSampleBufferGetNumSamples(sample) > 0 {
                    pts.append(CMSampleBufferGetOutputPresentationTimeStamp(sample))
                }
            }
            return pts
        }
        framePTS = pts.sorted()
        videoFrames = pts.count

        let audio = try await asset.loadTracks(withMediaType: .audio)
        audioTracks = audio.count
        var durations: [Double] = []
        for track in audio { durations.append(try await track.load(.timeRange).duration.seconds) }
        audioDurations = durations
    }
}

private func settings(scale: ScaleOption = .x2, frameRate: FrameRateTarget, dedupe: Bool = true) -> ExportSettings {
    ExportSettings(model: .anime, scale: scale, frameRate: frameRate, dedupe: dedupe, codec: .hevc, quality: .medium)
}

/// Exports `source` next to it as `out.<ext>` and returns the output URL.
private func export(_ source: URL, _ settings: ExportSettings, upscaler: any FrameUpscaler = NearestX2Upscaler(),
                    ext: String = "mp4") async throws -> URL {
    let info = try await InputInspector.inspect(source)
    let destination = source.deletingLastPathComponent().appendingPathComponent("out.\(ext)")
    let pipeline = VideoPipeline(input: info, settings: settings, destination: destination, upscaler: upscaler)
    let url = try await pipeline.run { _ in }
    #expect(url == destination)
    return url
}

/// Language, enabled state and ID of each audio track, in track order.
private func audioTrackFacts(_ url: URL) async throws -> [(language: String?, enabled: Bool, id: CMPersistentTrackID)] {
    var result: [(language: String?, enabled: Bool, id: CMPersistentTrackID)] = []
    for track in try await AVURLAsset(url: url).loadTracks(withMediaType: .audio) {
        let (language, enabled) = try await track.load(.languageCode, .isEnabled)
        result.append((language, enabled, track.trackID))
    }
    return result
}

private func cleanUp(_ source: URL) {
    try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
}

@Suite struct VideoPipelineTests {
    @Test func x2DoubleFps() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2, audioTracks: 1)
        defer { cleanUp(source) }
        let out = try await export(source, settings(frameRate: .double))
        let facts = try await OutputFacts(out)
        #expect(facts.width == 640 && facts.height == 360)
        #expect(abs(facts.videoFrames - 96) <= 2)
        #expect(abs(facts.videoDuration - 2) <= 0.05)
        #expect(facts.audioTracks == 1)
        // Evenly spaced at exactly 1/48 s (no timescale rounding).
        let step = CMTime(value: 1, timescale: 48)
        for (a, b) in zip(facts.framePTS, facts.framePTS.dropFirst()) { #expect(b - a == step) }
        let names = try FileManager.default.contentsOfDirectory(atPath: out.deletingLastPathComponent().path)
        #expect(!names.contains { $0.contains(".partial") })
    }

    @Test func noAudioSucceeds() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .original)))
        #expect(facts.width == 640 && facts.height == 360)
        #expect(facts.videoFrames == 24)
        #expect(facts.audioTracks == 0)
    }

    @Test(arguments: ["mov", "mp4"])
    func twoAudioTracksCopied(ext: String) async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 2,
                                                   audioLanguages: ["jpn", "eng"])
        defer { cleanUp(source) }
        let out = try await export(source, settings(frameRate: .original), ext: ext)
        let facts = try await OutputFacts(out)
        #expect(facts.audioTracks == 2)
        for duration in facts.audioDurations { #expect(abs(duration - 1) < 0.05) }

        let tracks = try await audioTrackFacts(out)
        #expect(tracks.map(\.language) == ["jpn", "eng"])
        // Only the first (default) track plays; both are alternatives of one group.
        #expect(tracks.map(\.enabled) == [true, false])
        let groups = try await AVURLAsset(url: out).load(.trackGroups)
        let audioIDs = Set(tracks.map(\.id))
        let groupIDs = groups.map { Set($0.trackIDs.map(\.int32Value)) }
        #expect(groupIDs.filter { !audioIDs.isDisjoint(with: $0) } == [audioIDs])
    }

    @Test func defaultAudioIsSourcesFirstEnabledTrack() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 2,
                                                   audioLanguages: ["jpn", "eng"], enabledAudioTrack: 1)
        defer { cleanUp(source) }
        let tracks = try await audioTrackFacts(try await export(source, settings(frameRate: .original), ext: "mov"))
        #expect(tracks.map(\.language) == ["jpn", "eng"])
        #expect(tracks.map(\.enabled) == [false, true])
    }

    @Test func undecodableAudioTrackIsSkippedWithWarning() async throws {
        // Track 1 has an unknown codec: MP4 refuses it as passthrough, and the
        // AAC fallback's reader accepts the output but fails to start (-11800 'fmt?').
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 2,
                                                   audioLanguages: ["jpn", "eng"], undecodableAudioTrack: 1)
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        #expect(info.audioTrackCount == 2)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     upscaler: NearestX2Upscaler())
        let facts = try await OutputFacts(try await pipeline.run { _ in })
        #expect(facts.width == 640 && facts.height == 360)
        #expect(facts.videoFrames == 24)
        #expect(facts.audioTracks == 1)
        #expect(abs(try #require(facts.audioDurations.first) - 1) < 0.05)
        #expect(try await audioTrackFacts(destination).map(\.language) == ["jpn"])
        #expect(await pipeline.warnings == ["Se omitió una pista de audio que no se pudo convertir."])
    }

    @Test(arguments: [("mp4", "mp4"), ("mp4", "mov"), ("mov", "mp4")])
    func containerMetadataCopied(sourceExt: String, outExt: String) async throws {
        let date = AVMutableMetadataItem()
        date.identifier = .quickTimeMetadataCreationDate
        date.value = "2026-07-14T18:30:05+0200" as NSString
        date.dataType = kCMMetadataBaseDataType_UTF8 as String
        let location = AVMutableMetadataItem()
        location.identifier = .quickTimeMetadataLocationISO6709
        location.value = "+40.4168-003.7038+650.000/" as NSString
        location.dataType = kCMMetadataBaseDataType_UTF8 as String
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 1,
                                                   pcmAudio: sourceExt == "mov", metadata: [date, location])
        defer { cleanUp(source) }
        let out = try await export(source, settings(frameRate: .original), ext: outExt)
        // MP4 stores them as ISO user data (uiso/date, uiso/loci): compare by common key.
        let metadata = try await AVURLAsset(url: out).load(.metadata)
        func value(_ key: AVMetadataKey) async throws -> String? {
            guard let item = metadata.first(where: { $0.commonKey == key }) else { return nil }
            return try await item.load(.stringValue)
        }
        #expect(try await value(.commonKeyCreationDate) == "2026-07-14T18:30:05+0200")
        #expect(try await value(.commonKeyLocation) == "+40.4168-003.7038+650.000/")
    }

    @Test func audioReencodedToAACWhenPassthroughUnavailable() async throws {
        // MP4 accepts LPCM passthrough, so force the fallback path.
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 1,
                                                   pcmAudio: true)
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     upscaler: NearestX2Upscaler())
        await pipeline.forceAudioReencode()
        let out = try await pipeline.run { _ in }
        let facts = try await OutputFacts(out)
        #expect(facts.audioTracks == 1)
        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .audio).first)
        let (formats, rate) = try await track.load(.formatDescriptions, .estimatedDataRate)
        let format = try #require(formats.first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEG4AAC)
        #expect(rate > 150_000)  // ~256 kbps target
        #expect(abs(try #require(facts.audioDurations.first) - 1) < 0.05)
    }

    @Test func pcmAudioPassthroughIntoMP4() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, audioTracks: 1,
                                                   pcmAudio: true)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .original)))
        #expect(facts.audioTracks == 1)
    }

    @Test func rotationPreserved() async throws {
        let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, transform: rotation)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .original)))
        #expect(facts.transform == rotation)
        #expect(facts.width == 640 && facts.height == 360)
    }

    @Test func cancelLeavesNothing() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2, audioTracks: 1)
        defer { cleanUp(source) }
        let dir = source.deletingLastPathComponent()
        let info = try await InputInspector.inspect(source)
        let destination = dir.appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .double), destination: destination,
                                     upscaler: NearestX2Upscaler())
        let callbacks = Counter()
        let task = Task {
            try await pipeline.run { _ in
                callbacks.increment()
                withUnsafeCurrentTask { $0?.cancel() }  // cancels the task running the export
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(callbacks.count >= 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.contains(".partial") })
        #expect(!names.contains("out.mp4"))
    }

    @Test func onTwosUpscalesOnlyUnique() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2, onTwos: true)
        defer { cleanUp(source) }
        let counting = CountingUpscaler(NearestX2Upscaler())
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .original), upscaler: counting))
        #expect(facts.videoFrames == 48)
        #expect(abs(counting.count - 24) <= 3)
    }

    @Test func allFramesUpscaledWithoutDedupe() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1, onTwos: true)
        defer { cleanUp(source) }
        let counting = CountingUpscaler(NearestX2Upscaler())
        _ = try await export(source, settings(frameRate: .original, dedupe: false), upscaler: counting)
        #expect(counting.count == 24)
    }

    @Test func audioInSync() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2, audioTracks: 1)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .double)))
        let audio = try #require(facts.audioDurations.first)
        #expect(abs(audio - facts.videoDuration) <= 1.0 / 48 + 0.001)
    }

    @Test func replacesExistingDestinationOnSuccess() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        try Data("old".utf8).write(to: destination)
        let facts = try await OutputFacts(try await export(source, settings(frameRate: .original)))
        #expect(facts.videoFrames == 24)
    }

    @Test func passthroughScaleUsesSourceSize() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(scale: .off, frameRate: .double),
                                                           upscaler: PassthroughUpscaler()))
        #expect(facts.width == 320 && facts.height == 180)
        #expect(abs(facts.videoFrames - 48) <= 2)
    }

    @Test func oddSourceCroppedToEvenOutput() async throws {
        let source = try await SyntheticVideo.make(width: 321, height: 181, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        let facts = try await OutputFacts(try await export(source, settings(scale: .off, frameRate: .double),
                                                           upscaler: PassthroughUpscaler()))
        #expect(facts.width == 320 && facts.height == 180)
        #expect(abs(facts.videoFrames - 48) <= 2)
    }

    @Test func h264HighProfileOutput() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        var h264 = settings(frameRate: .original)
        h264.codec = .h264
        let out = try await export(source, h264, ext: "mov")
        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)
        #expect(try await OutputFacts(out).videoFrames == 24)
    }

    @Test func anamorphicSourceKeepsCodedSizeAndPixelAspectRatio() async throws {
        // DV NTSC widescreen: 720×480 coded, PAR 32:27 (853×480 on screen).
        let source = try await SyntheticVideo.make(width: 720, height: 480, fps: 24, seconds: 1,
                                                   pixelAspectRatio: (32, 27), cleanAperture: (704, 480))
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        #expect(info.width == 720 && info.height == 480)
        // Players show the 704 px clean aperture stretched by 32:27.
        #expect(info.displayWidth == 834 && info.displayHeight == 480)
        #expect(info.pixelAspectRatio == PixelAspectRatio(horizontal: 32, vertical: 27))
        #expect(info.cleanAperture == CleanAperture(width: 704, height: 480))
        #expect(DisplayFormat.inputLine(info).hasPrefix("834×480 · "))

        for ext in ["mp4", "mov"] {
            let out = try await export(source, settings(frameRate: .original), ext: ext)
            let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
            let format = try #require(try await track.load(.formatDescriptions).first)
            let coded = CMVideoFormatDescriptionGetDimensions(format)
            #expect(coded.width == 1440 && coded.height == 960)
            #expect(InputInspector.pixelAspectRatio(format) == PixelAspectRatio(horizontal: 32, vertical: 27))
            #expect(InputInspector.cleanAperture(format) == CleanAperture(width: 1408, height: 960))
            #expect(try await OutputFacts(out).videoFrames == 24)
        }
    }

    @Test func squarePixelCleanApertureInventsNoPAR() async throws {
        // Clean aperture only (no PAR atom): naturalSize reads back 704×480.
        let source = try await SyntheticVideo.make(width: 720, height: 480, fps: 24, seconds: 1,
                                                   cleanAperture: (704, 480))
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        #expect(info.width == 720 && info.height == 480)
        #expect(info.pixelAspectRatio == nil)
        #expect(info.displayWidth == 704 && info.displayHeight == 480)
        let out = try await export(source, settings(frameRate: .original))
        let track = try #require(try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let coded = CMVideoFormatDescriptionGetDimensions(format)
        #expect(coded.width == 1440 && coded.height == 960)
        #expect(InputInspector.pixelAspectRatio(format) == nil)  // none, or 1:1
        #expect(InputInspector.cleanAperture(format) == CleanAperture(width: 1408, height: 960))
    }

    @Test func decodedSizeMismatchIsReported() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        let real = try await InputInspector.inspect(source)
        // As if the track declared another coded size than the decoder delivers.
        let info = InputInfo(url: real.url, width: 336, height: 180, fps: real.fps, frameDuration: real.frameDuration,
                             duration: real.duration, audioTrackCount: 0, isHDR: false, isInterlaced: false,
                             transform: .identity)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     upscaler: NearestX2Upscaler())
        do {
            _ = try await pipeline.run { _ in }
            Issue.record("expected decodedSize error")
        } catch let error as PipelineError {
            guard case let .decodedSize(expected, got) = error else { Issue.record("got \(error)"); return }
            #expect(expected == (336, 180) && got == (320, 180))
            #expect(error.errorDescription?.hasPrefix("Los fotogramas del vídeo miden 320×180") == true)
        }
    }

    /// ~29.87 fps with ±8 ms of PTS jitter (a phone-like VFR clip), 2 s.
    static let jitteredTimes: [CMTime] = (0..<59).map { k in
        let jitter: Int64 = [0, 700, -500, 300][k % 4]
        return CMTime(value: Int64((Double(k) * 90_000 / 29.87).rounded()) + (k == 0 ? 0 : jitter), timescale: 90_000)
    }

    @Test func vfrDoubleAtNonStandardRate() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 30, seconds: 2, audioTracks: 1,
                                                   frameTimes: Self.jitteredTimes)
        defer { cleanUp(source) }
        let inspected = try await InputInspector.inspect(source)
        // The inspected nominal rate, and one the old fps → 1/fps → fps round
        // trip mapped to another output rate than the plan (→ `.timing`).
        for fps in [inspected.fps, Double(Float(29.8095))] {
            let info = InputInfo(url: source, width: inspected.width, height: inspected.height, fps: fps,
                                 frameDuration: inspected.frameDuration, duration: inspected.duration,
                                 audioTrackCount: inspected.audioTrackCount, isHDR: false, isInterlaced: false,
                                 transform: .identity)
            let plan = try settings(frameRate: .double).plan(for: info)
            let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
            let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .double), destination: destination,
                                         upscaler: NearestX2Upscaler())
            let facts = try await OutputFacts(try await pipeline.run { _ in })
            #expect(facts.framePTS.first == .zero)
            for (a, b) in zip(facts.framePTS, facts.framePTS.dropFirst()) { #expect(b - a == plan.frameDuration) }
            let audio = try #require(facts.audioDurations.first)
            #expect(abs(audio - facts.videoDuration) <= plan.frameDuration.seconds + 0.001)
            #expect(abs(facts.videoDuration - 2) <= 0.05)
        }
    }

    @Test func upscalerFactorMustMatchSettings() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 1)
        defer { cleanUp(source) }
        await #expect(throws: PipelineError.self) {
            _ = try await export(source, settings(scale: .x4, frameRate: .original))
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        #expect(names == ["video.mp4"])
    }
}

@Suite struct PixelBufferConversionTests {
    @Test func rghaToBGRACrops() throws {
        let src = PixelBuffers.make(width: 5, height: 3, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.withLocked(src, readOnly: false) { b in
            for y in 0..<3 {
                let row = (b.data + y * b.rowBytes).assumingMemoryBound(to: Float16.self)
                for x in 0..<5 {
                    row[x * 4] = 1; row[x * 4 + 1] = 0.5; row[x * 4 + 2] = 0; row[x * 4 + 3] = 1
                }
            }
        }
        let dst = try PixelBuffers.tryToBGRA8(src, cropWidth: 4, cropHeight: 2)
        #expect(CVPixelBufferGetWidth(dst) == 4 && CVPixelBufferGetHeight(dst) == 2)
        #expect(CVPixelBufferGetPixelFormatType(dst) == kCVPixelFormatType_32BGRA)
        PixelBuffers.withLocked(dst, readOnly: true) { b in
            let p = b.data.assumingMemoryBound(to: UInt8.self)
            #expect(p[0] == 0 && abs(Int(p[1]) - 128) <= 1 && p[2] == 255 && p[3] == 255)
        }
    }

    @Test func cropLargerThanSourceThrows() {
        let src = PixelBuffers.make(width: 4, height: 4, format: kCVPixelFormatType_64RGBAHalf)
        #expect(throws: (any Error).self) { try PixelBuffers.tryToBGRA8(src, cropWidth: 6, cropHeight: 4) }
    }
}

@Suite struct BoundedChannelTests {
    @Test func deliversInOrderThenFinishes() async throws {
        let channel = BoundedChannel<Int>(capacity: 3)
        let producer = Task {
            for i in 0..<10 { try await channel.send(i) }
            channel.finish()
        }
        var received: [Int] = []
        while let value = try await channel.receive() { received.append(value) }
        try await producer.value
        #expect(received == Array(0..<10))
    }

    @Test func closeWakesBlockedSender() async throws {
        struct Boom: Error {}
        let channel = BoundedChannel<Int>(capacity: 1)
        try await channel.send(0)
        let producer = Task { try await channel.send(1) }  // blocks: channel full
        try await Task.sleep(for: .milliseconds(20))
        channel.close(throwing: Boom())
        await #expect(throws: Boom.self) { try await producer.value }
        await #expect(throws: Boom.self) { _ = try await channel.receive() }
    }

    @Test func cancellingAWaiterClosesTheChannel() async throws {
        let channel = BoundedChannel<Int>(capacity: 1)
        let consumer = Task { try await channel.receive() }
        try await Task.sleep(for: .milliseconds(20))
        consumer.cancel()
        await #expect(throws: CancellationError.self) { _ = try await consumer.value }
    }
}

// MARK: - Time-range export

/// `NearestX2Upscaler` that takes at least 10 ms per frame, so a short export
/// still reports progress many times.
private struct SlowNearestX2Upscaler: FrameUpscaler {
    let factor = 2
    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        Thread.sleep(forTimeInterval: 0.010)
        return try NearestX2Upscaler().upscale(src)
    }
}

final class FractionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func append(_ value: Double) { lock.withLock { values.append(value) } }
    var all: [Double] { lock.withLock { values } }
}

private func seconds(_ s: Int64) -> CMTime { CMTime(value: s, timescale: 1) }

/// Presentation time and marker of the first `count` frames, decoded to BGRA
/// (in presentation order). `scale`: the output's upscale factor.
private func frameMarkers(_ url: URL, scale: Int, count: Int) async throws -> [(pts: CMTime, marker: Int)] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    reader.add(output)
    #expect(reader.startReading())
    // Off the cooperative pool, like `OutputFacts`.
    let unchecked = Unchecked(output)
    let markers = try await BlockingQueue(label: "frameMarkers.read").run {
        var result: [(pts: CMTime, marker: Int)] = []
        while result.count < count, let sample = unchecked.value.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            result.append((CMSampleBufferGetPresentationTimeStamp(sample), SyntheticVideo.marker(in: pixels, scale: scale)))
        }
        return Unchecked(result)
    }
    reader.cancelReading()
    return markers.value
}

/// Start and duration (s) of each audio track's time range.
private func audioRanges(_ url: URL) async throws -> [(start: Double, duration: Double)] {
    var result: [(start: Double, duration: Double)] = []
    for track in try await AVURLAsset(url: url).loadTracks(withMediaType: .audio) {
        let range = try await track.load(.timeRange)
        result.append((range.start.seconds, range.duration.seconds))
    }
    return result
}

/// Start times (s) of the ticks of an `audioTicks` clip's first audio track,
/// decoded as played (edit list and priming applied).
private func audioTickOnsets(_ url: URL) async throws -> [Double] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let rate = Double(SyntheticVideo.sampleRate)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        AVLinearPCMIsBigEndianKey: false,
    ])
    reader.add(output)
    #expect(reader.startReading())
    let unchecked = Unchecked(output)
    return try await BlockingQueue(label: "audioTickOnsets.read").run {
        var onsets: [Double] = []
        var lastLoud = -Double.infinity
        while let sample = unchecked.value.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            let length = CMBlockBufferGetDataLength(block)
            var values = [Float](repeating: 0, count: length / 4)
            _ = values.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            for (i, value) in values.enumerated() where abs(value) > 0.05 {
                let t = start + Double(i) / rate
                if t - lastLoud > 0.5 { onsets.append(t) }  // first loud sample after a silence
                lastLoud = t
            }
        }
        return onsets
    }
}

/// Exports `range` of `source` next to it as `out.mp4`.
private func exportRange(_ source: URL, _ settings: ExportSettings, range: CMTimeRange,
                         upscaler: any FrameUpscaler = NearestX2Upscaler(), reencodeAudio: Bool = false,
                         progress: @Sendable (ExportProgress) -> Void = { _ in }) async throws -> URL {
    let info = try await InputInspector.inspect(source)
    let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
    let pipeline = VideoPipeline(input: info, settings: settings, destination: destination, range: range,
                                 upscaler: upscaler)
    if reencodeAudio { await pipeline.forceAudioReencode() }
    return try await pipeline.run(progress: progress)
}

@Suite struct RangeExportTests {
    static let fps = 24

    /// (a) The output starts at 0 with the source frame at 4 s; video and
    /// audio last the range and play in sync (passthrough AAC, passthrough
    /// PCM, AAC re-encode).
    @Test(arguments: [(false, false), (true, false), (false, true)])
    func originalRangeStartsAtZero(pcmSource: Bool, reencodeAudio: Bool) async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 10,
                                                   audioTracks: 1, pcmAudio: pcmSource, audioTicks: true,
                                                   frameMarker: true)
        defer { cleanUp(source) }
        let range = CMTimeRange(start: seconds(4), end: seconds(8))
        let out = try await exportRange(source, settings(frameRate: .original), range: range,
                                        reencodeAudio: reencodeAudio)
        let facts = try await OutputFacts(out)
        let frame = 1.0 / Double(Self.fps)
        #expect(abs(facts.videoDuration - 4) <= frame + 0.001)
        #expect(abs(facts.videoFrames - 4 * Self.fps) <= 1)
        #expect(facts.framePTS.first == .zero)
        let audio = try #require(try await audioRanges(out).first)
        #expect(abs(audio.start) <= 0.001)
        #expect(abs(audio.duration - 4) <= 0.05)
        // In sync: the source's ticks at 4 s, 5 s, … play at 0 s, 1 s, …
        // (the source itself is checked too, so the measure is trusted).
        let sourceTicks = try await audioTickOnsets(source)
        #expect(sourceTicks.count == 10)
        #expect(abs((sourceTicks.dropFirst(4).first ?? -1) - 4) <= 0.002)
        let ticks = try await audioTickOnsets(out)
        #expect(ticks.count == 4)
        for (k, tick) in ticks.enumerated() { #expect(abs(tick - Double(k)) <= 0.002, "tick \(k) at \(tick) s") }

        // The source's marker survives the round trip, and the output's first
        // frames are the source's frames from 4 s on.
        let sourceMarkers = try await frameMarkers(source, scale: 1, count: 3)
        #expect(sourceMarkers.map(\.marker) == [0, 1, 2])
        let markers = try await frameMarkers(out, scale: 2, count: 3)
        #expect(markers.map(\.marker) == [96, 97, 98])
        #expect(markers.first?.pts == .zero)
    }

    /// A start inside a frame (4.3 s at 24 fps): the frame on screen then
    /// (4.2917 s) is shown from 0, the next keeps its time, and passthrough
    /// AAC stays in sync. `range` is the window actually exported.
    @Test func midFrameStart() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 10,
                                                   audioTracks: 1, audioTicks: true, frameMarker: true)
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     range: CMTimeRange(start: CMTime(seconds: 4.3, preferredTimescale: 1000),
                                                        duration: seconds(3)),
                                     upscaler: NearestX2Upscaler())
        #expect(info.timeScale > 0)
        let range = try #require(pipeline.range)
        #expect(range.start.timescale == info.timeScale && range.end.timescale == info.timeScale)
        #expect(range.start == CMTime(value: 43, timescale: 10))
        #expect(range.duration == seconds(3))
        let out = try await pipeline.run { _ in }
        let facts = try await OutputFacts(out)
        #expect(facts.framePTS.first == .zero)
        #expect(abs(facts.videoDuration - 3) <= 0.001)
        let markers = try await frameMarkers(out, scale: 2, count: 2)
        #expect(markers.map(\.marker) == [103, 104])  // 103/24 s ≤ 4.3 s < 104/24 s
        #expect(markers.map(\.pts) == [.zero, CMTime(value: 104, timescale: 24) - range.start])
        // Source ticks at 5, 6, 7 s play at 0.7, 1.7, 2.7 s.
        let ticks = try await audioTickOnsets(out)
        #expect(ticks.count == 3)
        for (k, tick) in ticks.enumerated() {
            let expected = Double(5 + k) - range.start.seconds
            #expect(abs(tick - expected) <= 0.002, "tick \(k) at \(tick) s, expected \(expected) s")
        }
        #expect(abs(try #require(try await audioRanges(out).first).duration - 3) <= 0.05)
    }

    /// A clip shorter than the requested window, from 0: the whole clip.
    @Test func rangeFromZeroLongerThanClip() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 3,
                                                   audioTracks: 1, audioTicks: true, frameMarker: true)
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     range: CMTimeRange(start: .zero, duration: seconds(20)),
                                     upscaler: NearestX2Upscaler())
        #expect(pipeline.range == CMTimeRange(start: .zero, duration: seconds(3)))
        let facts = try await OutputFacts(try await pipeline.run { _ in })
        #expect(facts.videoFrames == 3 * Self.fps)
        #expect(facts.framePTS.first == .zero)
        #expect(abs(facts.videoDuration - 3) <= 0.001)
        #expect(abs(try #require(facts.audioDurations.first) - 3) <= 0.05)
        #expect(try await frameMarkers(destination, scale: 2, count: 1).first?.marker == 0)
        let ticks = try await audioTickOnsets(destination)
        #expect(ticks.count == 3)
        for (k, tick) in ticks.enumerated() { #expect(abs(tick - Double(k)) <= 0.002) }
    }

    /// (b) Interpolated, deduplicated range: 2·4·fps frames at exact 1/48 s
    /// spacing from 0.
    @Test func doubleDedupeRangeOnTwos() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 10,
                                                   audioTracks: 1, onTwos: true)
        defer { cleanUp(source) }
        let range = CMTimeRange(start: seconds(4), end: seconds(8))
        let facts = try await OutputFacts(try await exportRange(source, settings(frameRate: .double), range: range))
        #expect(abs(facts.videoFrames - 2 * 4 * Self.fps) <= 2)
        #expect(facts.framePTS.first == .zero)
        let step = CMTime(value: 1, timescale: Int32(2 * Self.fps))
        for (a, b) in zip(facts.framePTS, facts.framePTS.dropFirst()) { #expect(b - a == step) }
        #expect(abs(facts.videoDuration - 4) <= 0.05)
        let audio = try #require(facts.audioDurations.first)
        #expect(abs(audio - 4) <= 0.05)
    }

    /// (c) A range past the end is clamped to the video's duration.
    @Test func rangePastTheEndIsClamped() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 10,
                                                   audioTracks: 1, frameMarker: true)
        defer { cleanUp(source) }
        let info = try await InputInspector.inspect(source)
        let destination = source.deletingLastPathComponent().appendingPathComponent("out.mp4")
        let pipeline = VideoPipeline(input: info, settings: settings(frameRate: .original), destination: destination,
                                     range: CMTimeRange(start: seconds(7), end: seconds(12)),
                                     upscaler: NearestX2Upscaler())
        let range = try #require(pipeline.range)
        #expect(range.start == seconds(7))
        #expect(range.end == info.duration)
        let out = try await pipeline.run { _ in }
        let facts = try await OutputFacts(out)
        #expect(abs(facts.videoDuration - 3) <= 1.0 / Double(Self.fps) + 0.001)
        #expect(facts.framePTS.first == .zero)
        #expect(abs(try #require(facts.audioDurations.first) - 3) <= 0.05)
        #expect(try await frameMarkers(out, scale: 2, count: 1).first?.marker == 7 * Self.fps)
    }

    /// (d) A range entirely past the end is empty: `emptyRange`, nothing written.
    @Test func rangeEntirelyPastTheEndThrows() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 2)
        defer { cleanUp(source) }
        let error = await #expect(throws: PipelineError.self) {
            _ = try await exportRange(source, settings(frameRate: .original),
                                      range: CMTimeRange(start: seconds(3), end: seconds(10)))
        }
        guard case .emptyRange? = error else {
            Issue.record("expected emptyRange, got \(String(describing: error))")
            return
        }
        #expect(error?.errorDescription?.isEmpty == false)
        let names = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        #expect(names == ["video.mp4"])
    }

    /// (e) Progress is measured against the range: it climbs past one half
    /// before the end (against the whole 8 s it would stop at ¼) and ends at 1.
    /// The slow upscaler (≥ 10 ms × 48 frames) guarantees several interim
    /// reports, the last within ~10 frames of the end.
    @Test func progressReachesOneForRange() async throws {
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: Self.fps, seconds: 8)
        defer { cleanUp(source) }
        let log = FractionLog()
        _ = try await exportRange(source, settings(frameRate: .original),
                                  range: CMTimeRange(start: seconds(2), end: seconds(4)),
                                  upscaler: SlowNearestX2Upscaler()) { log.append($0.fraction) }
        let fractions = log.all
        #expect(fractions.last == 1)
        #expect(fractions.allSatisfy { (0...1).contains($0) })
        #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })
        #expect((fractions.dropLast().max() ?? 0) > 0.5)
    }

    /// A still that started before the range (one 2 s VFR frame at 1 s) is
    /// the first output frame, at 0; the next drawing keeps its time (3 s → 1 s).
    /// With `.double` the hold is interpolated over [0, 1 s) only, never before 0.
    @Test(arguments: [FrameRateTarget.original, .double])
    func holdStartedBeforeRangeIsKept(frameRate: FrameRateTarget) async throws {
        let ticks = Array(0...24) + Array(72..<144)  // 1/24 s; frame 24 at 1 s lasts until 3 s
        let times = ticks.map { CMTime(value: Int64($0), timescale: 24) }
        let source = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 6, frameTimes: times,
                                                   frameMarker: true)
        defer { cleanUp(source) }
        let out = try await exportRange(source, settings(frameRate: frameRate),
                                        range: CMTimeRange(start: seconds(2), end: seconds(5)))
        let facts = try await OutputFacts(out)
        #expect(facts.framePTS.first == .zero)
        #expect(abs(facts.videoDuration - 3) <= 0.05)
        let markers = try await frameMarkers(out, scale: 2, count: frameRate == .double ? 60 : 2)
        #expect(markers.first?.marker == 24)
        #expect(markers.first?.pts == .zero)
        // Until the next drawing (1 s) only the hold pair 24 → 25 is shown:
        // nothing from before the range.
        let hold = markers.filter { $0.pts < seconds(1) }
        #expect(hold.allSatisfy { [24, 25].contains($0.marker) })
        if frameRate == .original {
            #expect(markers.map(\.marker) == [24, 25])
            #expect(markers.last?.pts == seconds(1))
        } else {
            // `.double` runs on the VFR clip's nominal-rate grid (≈ 32 fps, not
            // 48), so no frame lands on 1 s: the hold has reached 25 before it.
            #expect(hold.count > 1 && hold.last?.marker == 25)
        }
    }
}

/// The decoder's range handling, fed synthetic samples: real readers already
/// stamp the frame on screen at the range start with the start time, but may
/// also deliver frames before it (sample boundaries, decode order).
@Suite struct RangeDecoderTests {
    static let window = CMTimeRange(start: CMTime(value: 20, timescale: 1), end: CMTime(value: 40, timescale: 1))
    static let frame = CMTime(value: 1, timescale: 24)

    /// One BGRA sample per time (ticks of 1/240 s), 1/24 s long.
    private static func samples(_ ticks: [Int64]) throws -> [CMSampleBuffer] {
        try ticks.map { tick in
            let pixels = try PixelBuffers.tryMake(width: 64, height: 36, format: kCVPixelFormatType_32BGRA)
            let format = try CMVideoFormatDescription(imageBuffer: pixels)
            let timing = CMSampleTimingInfo(duration: frame, presentationTimeStamp: CMTime(value: tick, timescale: 240),
                                            decodeTimeStamp: .invalid)
            return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
        }
    }

    /// Decodes `ticks` (1/240 s) through a decoder with `window`: the PTS
    /// and duration of each frame, and which input sample it is.
    private static func decode(_ ticks: [Int64], window: CMTimeRange? = Self.window) throws
        -> [(pts: CMTime, duration: CMTime, input: Int)] {
        let input = try samples(ticks)
        var queue = input
        let decoder = Decoder(samples: { queue.isEmpty ? nil : queue.removeFirst() }, dedupe: false,
                              fallbackDuration: frame, codedSize: (64, 36), window: window)
        var result: [(pts: CMTime, duration: CMTime, input: Int)] = []
        while let out = try decoder.next() {
            let pixels = try #require(out.pixels)
            let index = try #require(input.firstIndex { CMSampleBufferGetImageBuffer($0) === pixels })
            #expect(out.source.index == result.count)
            result.append((out.source.pts, out.duration, index))
        }
        return result
    }

    private static func t(_ ticks: Int64) -> CMTime { CMTime(value: ticks, timescale: 240) }

    @Test func frameBeforeStartIsShownAtZero() throws {
        // 19.9 s and 19.983 s precede the start: the later one is on screen at 20 s.
        let out = try Self.decode([4776, 4796, 4810, 4820])
        #expect(out.map(\.input) == [1, 2, 3])
        #expect(out.map(\.pts) == [.zero, Self.t(10), Self.t(20)])
        // It keeps its end time (19.983 s + 1/24 s → 0.025 s).
        #expect(out[0].duration == Self.t(6))
    }

    @Test func frameExactlyAtStartWins() throws {
        let out = try Self.decode([4795, 4800, 4810])
        #expect(out.map(\.input) == [1, 2])
        #expect(out.map(\.pts) == [.zero, Self.t(10)])
    }

    @Test func firstFrameAfterStartIsMovedToZero() throws {
        // The reader delivered nothing for 20 s…20.5 s: the first frame is held from 0.
        let out = try Self.decode([4920, 4930])
        #expect(out.map(\.pts) == [.zero, Self.t(130)])
        #expect(out[0].duration == Self.t(130))  // until its own end, 0.5 s + 1/24 s
    }

    @Test func onlyFramesBeforeStartStillGiveOne() throws {
        // A single long still that began before the range.
        let out = try Self.decode([4560])
        #expect(out.map(\.input) == [0])
        #expect(out.map(\.pts) == [.zero])
    }

    @Test func framesAtOrAfterTheEndAreSkipped() throws {
        let out = try Self.decode([4800, 9590, 9600, 9610])
        #expect(out.map(\.input) == [0, 1])
        #expect(out.map(\.pts) == [.zero, Self.t(4790)])
    }

    @Test func noWindowKeepsSourceTimes() throws {
        let out = try Self.decode([-10, 0, 10], window: nil)
        #expect(out.map(\.pts) == [Self.t(-10), .zero, Self.t(10)])
    }
}
