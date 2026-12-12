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
