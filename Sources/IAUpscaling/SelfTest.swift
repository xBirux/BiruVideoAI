import Foundation
import ImageIO
import UniformTypeIdentifiers
import UpscaleCore

/// Hidden command-line diagnostics, run from `App.init()` before any UI.
enum SelfTest {
    /// `--check-models`: where each model is resolved from.
    static func checkModels() -> Never {
        var failed = false
        for model in UpscaleModel.allCases {
            do {
                print("\(model.fileName): \(try ModelCatalog.url(for: model).path(percentEncoded: false))")
            } catch {
                print("\(model.fileName): ERROR \(error)")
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

    /// `--selftest-preview <input> <after.png> [--seconds S] [--scale 2|4|off]`: the
    /// preview path (frame grab + real upscaler), writing the "after" image.
    static func preview(_ args: [String]) -> Never {
        guard args.count >= 2 else {
            fail("uso: --selftest-preview <entrada> <despues.png> [--seconds S] [--scale 2|4|off]", code: 2)
        }
        let input = URL(filePath: args[0]), png = URL(filePath: args[1])
        let seconds = option("--seconds", in: args).flatMap(Double.init) ?? 0.5
        let scale: ScaleOption = switch option("--scale", in: args) {
        case "4": .x4
        case "off": .off
        default: .x2
        }
        run {
            let info = try await InputInspector.inspect(input)
            let clock = ContinuousClock()
            let start = clock.now
            let result = try await PreviewRenderer().render(info, at: seconds, model: .anime, scale: scale)
            let after = result.after ?? result.before
            print("antes: \(result.before.image.width)×\(result.before.image.height) · después: "
                  + "\(after.image.width)×\(after.image.height) · \(clock.now - start)")
            guard let dest = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(dest, after.image, nil)
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
            print("escrito: \(png.path(percentEncoded: false))")
        }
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
