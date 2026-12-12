import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

/// `NearestX2Upscaler` that takes at least 10 ms per frame, so a short export
/// still reports progress many times.
struct SlowNearestX2Upscaler: FrameUpscaler {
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

func seconds(_ s: Int64) -> CMTime { CMTime(value: s, timescale: 1) }

/// Presentation time and marker of the first `count` frames, decoded to BGRA
/// (in presentation order). `scale`: the output's upscale factor.
func frameMarkers(_ url: URL, scale: Int, count: Int) async throws -> [(pts: CMTime, marker: Int)] {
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
func audioRanges(_ url: URL) async throws -> [(start: Double, duration: Double)] {
    var result: [(start: Double, duration: Double)] = []
    for track in try await AVURLAsset(url: url).loadTracks(withMediaType: .audio) {
        let range = try await track.load(.timeRange)
        result.append((range.start.seconds, range.duration.seconds))
    }
    return result
}

/// Start times (s) of the ticks of an `audioTicks` clip's first audio track,
/// decoded as played (edit list and priming applied).
func audioTickOnsets(_ url: URL) async throws -> [Double] {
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
func exportRange(_ source: URL, _ settings: ExportSettings, range: CMTimeRange,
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
