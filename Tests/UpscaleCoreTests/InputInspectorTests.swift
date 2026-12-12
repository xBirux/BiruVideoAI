import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import UpscaleCore

@Suite struct InputInspectorTests {
    @Test func inspectsSyntheticVideo() async throws {
        let url = try await SyntheticVideo.make(width: 320, height: 180, fps: 24, seconds: 2)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let info = try await InputInspector.inspect(url)
        #expect(info.width == 320 && info.height == 180)
        #expect(abs(info.fps - 24) < 0.5)
        #expect(abs(info.frameDuration.seconds - 1.0 / 24) < 0.002)
        #expect(abs(info.duration.seconds - 2) < 0.1)
        #expect(!info.hasAudio && info.audioTrackCount == 0)
        #expect(!info.isHDR && !info.isInterlaced)
        #expect(info.transform == .identity)
        #expect(info.url == url)
    }

    @Test func vfrFrameDurationIsNominalNotMinimum() async throws {
        let url = try await SyntheticVideo.make(width: 320, height: 180, fps: 30, seconds: 2,
                                                frameTimes: VideoPipelineTests.jitteredTimes)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let info = try await InputInspector.inspect(url)
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let minimum = try await track.load(.minFrameDuration)
        #expect(minimum.seconds < 1 / 31)  // jitter makes the shortest interval much shorter
        // Exact rational 1/nominal (rounded to 1/1000 fps).
        let rational = try #require(FrameRateTarget.sourceRational(info.fps))
        #expect(info.frameDuration == FrameRateTarget.duration(fps: rational))
        #expect(abs(info.frameDuration.seconds * info.fps - 1) < 1e-4)
        // `.original` bitrate follows the nominal rate, not 1/minimum.
        let plan = try ExportSettingsTests.settings().plan(for: info)
        #expect(plan.frameDuration == info.frameDuration)
    }

    @Test func ntscNominalRateSnaps() throws {
        let rational = try #require(FrameRateTarget.sourceRational(Double(Float(29.97003))))
        #expect(FrameRateTarget.duration(fps: rational) == CMTime(value: 1001, timescale: 30000))
    }

    @Test func unusableDurationsAreRejected() {
        #expect(!InputInspector.isUsableDuration(.indefinite))
        #expect(!InputInspector.isUsableDuration(.invalid))
        #expect(!InputInspector.isUsableDuration(.positiveInfinity))
        #expect(!InputInspector.isUsableDuration(.zero))
        #expect(!InputInspector.isUsableDuration(CMTime(value: -1, timescale: 600)))
        #expect(InputInspector.isUsableDuration(CMTime(value: 1, timescale: 600)))
    }

    @Test func rejectsNonVideo() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try "hola".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: InputError.unreadable) { try await InputInspector.inspect(url) }
    }

    @Test func messages() {
        #expect(InputError.unreadable.errorDescription
            == "Este formato no lo puede leer macOS. Conviértelo a MP4 sin pérdida (remux) y vuelve a intentarlo.")
        #expect(InputError.noVideo.errorDescription == "El archivo no contiene pista de vídeo.")
    }
}
