import CoreMedia
import Testing
@testable import UpscaleCore

@Suite struct ExportSettingsTests {
    static func input(_ w: Int, _ h: Int, fps: Double = 23.976) -> InputInfo {
        InputInfo(url: URL(fileURLWithPath: "/tmp/x.mp4"), width: w, height: h, fps: fps,
                  frameDuration: CMTime(value: 1001, timescale: 24000),
                  duration: CMTime(seconds: 10, preferredTimescale: 600),
                  audioTrackCount: 1, isHDR: false, isInterlaced: false, transform: .identity)
    }

    static func settings(scale: ScaleOption = .x2, fps: FrameRateTarget = .original,
                         codec: Codec = .hevc, quality: Quality = .high) -> ExportSettings {
        ExportSettings(model: .anime, scale: scale, frameRate: fps, dedupe: true, codec: codec, quality: quality)
    }

    @Test func planFor720pAnimeX2Double() throws {
        let plan = try Self.settings(fps: .double).plan(for: Self.input(1280, 720))
        #expect(plan.width == 2560 && plan.height == 1440)
        #expect(abs(plan.frameDuration.seconds - 1 / 47.952) < 1e-5)
        let expected = 2560.0 * 1440 * 47.952 * 0.08
        #expect(abs(Double(plan.bitrate) - expected) / expected < 0.01)
        let secs = 10.0
        let est = Double(plan.bitrate) * secs / 8 + 256_000 * secs / 8
        #expect(abs(Double(plan.estimatedBytes) - est) / est < 0.001)
    }

    @Test func originalKeepsFrameDuration() throws {
        let plan = try Self.settings().plan(for: Self.input(1280, 720))
        #expect(plan.frameDuration == CMTime(value: 1001, timescale: 24000))
    }

    @Test func rejects8KOverflow() throws {
        let ok = try Self.settings(scale: .x4).plan(for: Self.input(1920, 1080))
        #expect(ok.width == 7680 && ok.height == 4320)
        #expect(throws: PlanError.tooLarge) { try Self.settings(scale: .x4).plan(for: Self.input(2560, 1440)) }
        // portrait-safe
        #expect(throws: PlanError.tooLarge) { try Self.settings(scale: .x4).plan(for: Self.input(1440, 2560)) }
        _ = try Self.settings(scale: .x4).plan(for: Self.input(1080, 1920))
    }

    @Test func h264LimitedTo4K() throws {
        _ = try Self.settings(scale: .x2, codec: .h264).plan(for: Self.input(2048, 1152))
        _ = try Self.settings(scale: .x2, codec: .h264).plan(for: Self.input(1920, 1080))
        #expect(throws: PlanError.h264TooLarge) {
            try Self.settings(scale: .x2, codec: .h264).plan(for: Self.input(2560, 1440))
        }
        #expect(throws: PlanError.h264TooLarge) {
            try Self.settings(scale: .x2, codec: .h264).plan(for: Self.input(1440, 2560))
        }
        _ = try Self.settings(scale: .x2, codec: .hevc).plan(for: Self.input(2560, 1440))
    }

    @Test func h264BitrateIs1_5xHEVC() throws {
        let h = try Self.settings(codec: .hevc).plan(for: Self.input(640, 360))
        let a = try Self.settings(codec: .h264).plan(for: Self.input(640, 360))
        #expect(abs(Double(a.bitrate) / Double(h.bitrate) - 1.5) < 0.001)
    }

    @Test func evenDimensions() throws {
        let plan = try Self.settings(scale: .x2).plan(for: Self.input(853, 480))
        #expect(plan.width == 1706 && plan.height == 960)
        let odd = try Self.settings(scale: .off).plan(for: Self.input(853, 481))
        #expect(odd.width == 852 && odd.height == 480)
    }

    @Test func anamorphicPlanScalesCodedSizeAndKeepsShape() throws {
        let base = Self.input(720, 480)
        let info = InputInfo(url: base.url, width: 720, height: 480, fps: 29.97, frameDuration: base.frameDuration,
                             duration: base.duration, audioTrackCount: 1, isHDR: false, isInterlaced: false,
                             transform: .identity, pixelAspectRatio: PixelAspectRatio(horizontal: 32, vertical: 27),
                             cleanAperture: CleanAperture(width: 704, height: 480, horizontalOffset: 2))
        // Display size: clean aperture width × PAR (704 × 32/27 ≈ 834).
        #expect(info.displayWidth == 834 && info.displayHeight == 480)
        let plan = try Self.settings(scale: .x2).plan(for: info)
        #expect(plan.width == 1440 && plan.height == 960)
        #expect(plan.displayWidth == 1669 && plan.displayHeight == 960)
        #expect(plan.pixelAspectRatio == PixelAspectRatio(horizontal: 32, vertical: 27))
        #expect(plan.cleanAperture == CleanAperture(width: 1408, height: 960, horizontalOffset: 4))
        #expect(DisplayFormat.planLine(plan).hasPrefix("→ 1669×960 · "))
        // Without a clean aperture: coded width × PAR.
        let full = InputInfo(url: base.url, width: 720, height: 480, fps: 29.97, frameDuration: base.frameDuration,
                             duration: base.duration, audioTrackCount: 1, isHDR: false, isInterlaced: false,
                             transform: .identity, pixelAspectRatio: PixelAspectRatio(horizontal: 32, vertical: 27))
        #expect(full.displayWidth == 853)
        #expect(try Self.settings(scale: .x2).plan(for: full).displayWidth == 1707)
        // Square pixels are stored as "none".
        let square = InputInfo(url: base.url, width: 640, height: 360, fps: 24, frameDuration: base.frameDuration,
                               duration: base.duration, audioTrackCount: 0, isHDR: false, isInterlaced: false,
                               transform: .identity, pixelAspectRatio: PixelAspectRatio(horizontal: 1, vertical: 1))
        #expect(square.pixelAspectRatio == nil && square.displayWidth == 640)
    }

    @Test func pixelAspectRatioFromDisplayWidth() {
        // Track header width 853.333 (16.16 fixed point) over 720 coded → 32:27.
        #expect(PixelAspectRatio.from(displayWidth: 853.33331, codedWidth: 720)
            == PixelAspectRatio(horizontal: 32, vertical: 27))
        #expect(PixelAspectRatio.from(displayWidth: 1920, codedWidth: 1440)
            == PixelAspectRatio(horizontal: 4, vertical: 3))
        #expect(PixelAspectRatio.from(displayWidth: 640, codedWidth: 720)
            == PixelAspectRatio(horizontal: 8, vertical: 9))
        // A rounded display width gives a close ratio that reproduces it.
        #expect(PixelAspectRatio.displayWidth(720, PixelAspectRatio.from(displayWidth: 853, codedWidth: 720)) == 853)
        // Square pixels.
        #expect(PixelAspectRatio.from(displayWidth: 720, codedWidth: 720) == nil)
        #expect(PixelAspectRatio.from(displayWidth: 720.2, codedWidth: 720) == nil)
        #expect(PixelAspectRatio.from(displayWidth: .nan, codedWidth: 720) == nil)
    }

    @Test func dedupeDefaultsFollowModelFamily() {
        #expect(UpscaleModel.anime.defaultDedupe)
        #expect(!UpscaleModel.generalLow.defaultDedupe && !UpscaleModel.generalMedium.defaultDedupe
            && !UpscaleModel.generalHigh.defaultDedupe)
        var s = Self.settings()  // anime, dedupe on
        s.model = .generalMedium
        s.applyModelDefaults(previous: .anime)
        #expect(!s.dedupe)  // Vídeo real: off
        s.dedupe = true  // the user turns it back on…
        s.model = .generalHigh
        s.applyModelDefaults(previous: .generalMedium)
        #expect(s.dedupe)  // …and a denoise change keeps it
        s.model = .anime
        s.dedupe = false
        s.applyModelDefaults(previous: .generalHigh)
        #expect(s.dedupe)  // back to Anime: on
    }

    @Test func dedupeAcrossTheTwoAnimeModels() {
        #expect(UpscaleModel.anime.defaultDedupe && UpscaleModel.animeSoft.defaultDedupe)
        var s = Self.settings()  // anime, dedupe on
        s.dedupe = false  // the user turns it off…
        s.model = .animeSoft
        s.applyModelDefaults(previous: .anime)
        #expect(!s.dedupe)  // …and Anime → Anime (suave) keeps it off
        s.dedupe = true
        s.model = .anime
        s.applyModelDefaults(previous: .animeSoft)
        #expect(s.dedupe)  // Anime (suave) → Anime keeps it on
        s.dedupe = false
        s.model = .animeSoft
        s.applyModelDefaults(previous: .anime)
        s.model = .generalLow
        s.applyModelDefaults(previous: .animeSoft)
        #expect(!s.dedupe)  // Anime (suave) → Vídeo real: off
        s.dedupe = true
        s.model = .generalMedium
        s.applyModelDefaults(previous: .generalLow)
        s.model = .animeSoft
        s.dedupe = false
        s.applyModelDefaults(previous: .generalMedium)
        #expect(s.dedupe)  // Vídeo real → Anime (suave): on
        s.model = .generalHigh
        s.applyModelDefaults(previous: .animeSoft)
        #expect(!s.dedupe)  // and back to Vídeo real: off
    }

    @Test func frameRateNotHigher() throws {
        #expect(throws: PlanError.frameRateNotHigher) {
            try Self.settings(fps: .fps60).plan(for: Self.input(640, 360, fps: 60))
        }
    }

    @Test func messages() {
        #expect(PlanError.tooLarge.errorDescription == "La salida superaría 8K (7680×4320). Elige una escala menor.")
        #expect(PlanError.h264TooLarge.errorDescription == "H.264 solo admite hasta 4096×2304. Usa HEVC o una escala menor.")
        #expect(PlanError.frameRateNotHigher.errorDescription == "El vídeo ya tiene esa tasa de fotogramas o más.")
    }

    @Test func warnings() {
        var i = Self.input(640, 360)
        #expect(i.warnings.isEmpty)
        i = InputInfo(url: i.url, width: 640, height: 360, fps: 24, frameDuration: i.frameDuration,
                      duration: i.duration, audioTrackCount: 0, isHDR: true, isInterlaced: true, transform: .identity)
        #expect(i.warnings == ["Se procesará como SDR", "El vídeo es entrelazado; el resultado puede mostrar peine"])
        #expect(!i.hasAudio)
    }
}
