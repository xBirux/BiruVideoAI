import AVFoundation
import Foundation
import UpscaleCore

/// Hidden command-line diagnostics, run from `App.init()` before any UI.
enum SelfTest {
    /// `--check-models`: where each model file is resolved from.
    static func checkModels() -> Never {
        var failed = false
        for name in UpscaleModel.allModelFiles {
            do {
                print("\(name): \(try ModelCatalog.url(fileName: name).path(percentEncoded: false))")
            } catch {
                print("\(name): ERROR \(error)")
                failed = true
            }
        }
        exit(failed ? 1 : 0)
    }

    /// `--selftest-export <input> <output> [--frames off|x2|60|120] [--scale 2|4|off]`:
    /// a full export with the app's default settings and the real models.
    static func export(_ args: [String]) -> Never {
        guard args.count >= 2 else {
            fail("uso: --selftest-export <entrada> <salida> [--frames off|x2|60|120] [--scale 2|4|off]", code: 2)
        }
        let input = URL(filePath: args[0]), output = URL(filePath: args[1])
        var settings = ExportSettings.appDefaults
        if let value = option("--frames", in: args) {
            switch value {
            case "off": settings.frameRate = .original
            case "x2": settings.frameRate = .double
            case "60": settings.frameRate = .fps60
            case "120": settings.frameRate = .fps120
            default: fail("--frames: \(value)", code: 2)
            }
        }
        if let value = option("--scale", in: args) {
            switch value {
            case "2": settings.scale = .x2
            case "4": settings.scale = .x4
            case "off": settings.scale = .off
            default: fail("--scale: \(value)", code: 2)
            }
        }
        let finalSettings = settings
        run {
            let info = try await InputInspector.inspect(input)
            print("entrada: \(input.lastPathComponent) · \(DisplayFormat.inputLine(info))")
            for warning in info.warnings { print("aviso: \(warning)") }
            print("ajustes: \(finalSettings)")
            print("plan: \(DisplayFormat.planLine(try finalSettings.plan(for: info), transform: info.transform))")
            let clock = ContinuousClock()
            let start = clock.now
            let pipeline = VideoPipeline(input: info, settings: finalSettings, destination: output)
            let url = try await pipeline.run { print("progreso: \(DisplayFormat.progressLine($0))") }
            for warning in await pipeline.warnings { print("aviso: \(warning)") }
            print("terminado en \(clock.now - start): \(url.path(percentEncoded: false))")
        }
    }

    /// `--selftest-preview <input> <out.mp4> [--start S] [--seconds 20]`: the
    /// app's preview flow (`AppModel.open` → `renderPreview`) with the app's
    /// default settings and the real models; the clip is copied to `out.mp4`.
    /// Without `--start` the window is the app's default one; `--start S`
    /// renders `S … S + seconds` as the pipeline clamps it to the video.
    static func preview(_ args: [String]) -> Never {
        guard args.count >= 2 else {
            fail("uso: --selftest-preview <entrada> <salida.mp4> [--start S] [--seconds 20]", code: 2)
        }
        let input = URL(filePath: args[0]), output = URL(filePath: args[1])
        let start = option("--start", in: args).map { value -> Double in
            guard let start = Double(value) else { fail("--start: \(value)", code: 2) }
            return start
        }
        let seconds = option("--seconds", in: args).map { value -> Double in
            guard let seconds = Double(value), seconds > 0 else { fail("--seconds: \(value)", code: 2) }
            return seconds
        } ?? PreviewWindow.defaultLength
        run { try await previewFlow(input: input, output: output, start: start, seconds: seconds) }
    }

    @MainActor
    private static func previewFlow(input: URL, output: URL, start: Double?, seconds: Double) async throws {
        let model = AppModel()
        model.previewLength = seconds
        await model.open(input)
        if let error = model.inputError { throw SelfTestError(message: error) }
        guard let info = model.input else { throw SelfTestError(message: "no se abrió la entrada") }
        print("entrada: \(input.lastPathComponent) · \(DisplayFormat.inputLine(info))")
        print("ajustes: \(model.settings)")
        // `--start` goes to the pipeline as is (it clamps a window past the
        // end); without it, the timeline's default window.
        let window = start.map {
            CMTimeRange(start: CMTime(seconds: $0, preferredTimescale: 600),
                        duration: CMTime(seconds: seconds, preferredTimescale: 600))
        }
        if let window {
            print("ventana pedida: \(window.start.seconds) s + \(window.duration.seconds) s")
        } else {
            print("ventana pedida: \(model.previewStart) s + \(model.previewDuration) s (por defecto)")
        }

        let clock = ContinuousClock()
        let began = clock.now
        model.renderPreview(window: window)
        var lastPrinted = -1
        while case let .rendering(fraction) = model.previewState {
            let percent = Int(fraction * 100)
            if percent / 10 != lastPrinted / 10 {
                print("progreso: \(percent) %")
                lastPrinted = percent
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let wall = clock.now - began
        switch model.previewState {
        case let .ready(clipURL, range):
            print("ventana: \(range.start.seconds) s … \(range.end.seconds) s (\(range.duration.seconds) s)")
            let facts = try await clipFacts(clipURL)
            print("clip: \(facts.duration) s · \(facts.frames) fotogramas · \(facts.width)×\(facts.height) · "
                  + "audio: \(facts.audioTracks) · \(wall)")
            if let speed = model.measuredSpeed {
                print(String(format: "velocidad: %.1f fps de origen", speed.sourceFramesPerSecond))
            }
            if let estimate = model.estimatedExportDuration {
                print("exportación completa estimada: \(DisplayFormat.clock(Double(estimate.components.seconds)))")
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: output.path(percentEncoded: false)) { try fm.removeItem(at: output) }
            try fm.copyItem(at: clipURL, to: output)
            print("escrito: \(output.path(percentEncoded: false))")
            model.cancelPreview()
            await model.waitForPreviews()
            let left = fm.fileExists(atPath: clipURL.path(percentEncoded: false))
            print("temporal borrado: \(left ? "NO" : "sí")")
            if left { throw SelfTestError(message: "el clip temporal sigue en disco") }
        case let .failed(message):
            throw SelfTestError(message: message)
        default:
            throw SelfTestError(message: "estado inesperado: \(model.previewState)")
        }
    }

    private struct SelfTestError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct ClipFacts {
        let duration: Double
        let frames: Int
        let width: Int
        let height: Int
        let audioTracks: Int
    }

    /// Counts the clip's video samples and reads its duration and size.
    private nonisolated static func clipFacts(_ url: URL) async throws -> ClipFacts {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw SelfTestError(message: "el clip no tiene vídeo")
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let size = try await video.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var frames = 0
        while let sample = out.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { frames += 1 }
        }
        return ClipFacts(duration: duration, frames: frames, width: Int(size.width), height: Int(size.height),
                         audioTracks: audio.count)
    }

    // MARK: - Helpers

    private static func option(_ name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Runs `body` off the main thread, parks the main thread, exits 0 or 1.
    private static func run(_ body: @escaping @Sendable () async throws -> Void) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task.detached {
            do {
                try await body()
                exit(0)
            } catch {
                fail("ERROR: \(AppModel.describe(error))", code: 1)
            }
        }
        dispatchMain()
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }
}
