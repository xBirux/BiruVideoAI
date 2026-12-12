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

    @Test func pixelAspectRatioFallsBackToTrackDisplaySize() throws {
        func format(par: (Int, Int)?, aperture: (Int, Int)? = nil) throws -> CMVideoFormatDescription {
            var ext: [String: Any] = [:]
            if let par {
                ext[kCMFormatDescriptionExtension_PixelAspectRatio as String] = [
                    kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String: par.0,
                    kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String: par.1,
                ]
            }
            if let aperture {
                ext[kCMFormatDescriptionExtension_CleanAperture as String] = [
                    kCMFormatDescriptionKey_CleanApertureWidth as String: aperture.0,
                    kCMFormatDescriptionKey_CleanApertureHeight as String: aperture.1,
                    kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String: 0,
                    kCMFormatDescriptionKey_CleanApertureVerticalOffset as String: 0,
                ]
            }
            var fd: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264,
                                                        width: 720, height: 480,
                                                        extensions: ext.isEmpty ? nil : ext as CFDictionary,
                                                        formatDescriptionOut: &fd)
            #expect(status == noErr)
            return try #require(fd)
        }
        let anamorphic = CGSize(width: 853.33331, height: 480)
        // No extension: derived from naturalSize.width / coded width.
        #expect(InputInspector.pixelAspectRatio(try format(par: nil), naturalSize: anamorphic)
            == PixelAspectRatio(horizontal: 32, vertical: 27))
        // The extension wins when present.
        #expect(InputInspector.pixelAspectRatio(try format(par: (8, 9)), naturalSize: anamorphic)
            == PixelAspectRatio(horizontal: 8, vertical: 9))
        // naturalSize is clean aperture × PAR: square pixels with a 704 px
        // aperture read back as 704 wide (not 44:45), anamorphic as 704·32/27.
        #expect(InputInspector.pixelAspectRatio(try format(par: nil, aperture: (704, 480)),
                                                naturalSize: CGSize(width: 704, height: 480)) == nil)
        #expect(InputInspector.pixelAspectRatio(try format(par: nil, aperture: (704, 480)),
                                                naturalSize: CGSize(width: 834.37036, height: 480))
            == PixelAspectRatio(horizontal: 32, vertical: 27))
        // Square, or heights differ (not a pure horizontal stretch): none.
        #expect(InputInspector.pixelAspectRatio(try format(par: nil), naturalSize: CGSize(width: 720, height: 480)) == nil)
        #expect(InputInspector.pixelAspectRatio(try format(par: nil), naturalSize: CGSize(width: 853, height: 540)) == nil)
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
