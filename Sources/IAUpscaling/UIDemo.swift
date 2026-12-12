import AppKit
import CoreVideo
import Foundation
import SwiftUI
import Synchronization
import UpscaleCore

/// Hidden `--ui-demo <video> [state] [options]` (`video` as a `file://` URL, see
/// `parse`): opens `video` and puts the
/// window into `state` by itself, so it can be captured with `screencapture -l`
/// without driving the UI. When the state is reached it prints
/// `UIDEMO window=<windowNumber> state=<state>` and keeps running until killed.
///
/// States: `empty`, `loaded` (default), `rendering`, `ready` (curtain at 50 %),
/// `exporting`, `exporting-ready` (an export over a ready comparison, which
/// pauses), `done`. `rendering` and the exports use the real model but stall
/// after part of the frames, so the state holds still; `ready` and `done` run
/// the real engines to the end.
///
/// Options (all process-local): `--appearance light|dark`,
/// `--reduce-transparency`, `--increase-contrast` (SwiftUI environment
/// overrides), `--size WxH` (window content size, default 1240×800);
/// for `done`, `--warnings` (shows a sample export warning) and
/// `--style real` (selects Vídeo real once the export has finished);
/// `--start S` (where the preview window starts, in seconds).
// Ships in release builds on purpose (`make app` is what gets captured); inert without `--ui-demo`.
struct UIDemo {
    enum State: String, CaseIterable {
        case empty, loaded, rendering, ready, exporting, done
        case exportingReady = "exporting-ready"
    }

    let video: URL
    let state: State
    var appearance: NSAppearance.Name?
    var reduceTransparency = false
    var increaseContrast = false
    var size = CGSize(width: 1240, height: 800)
    var showsWarnings = false
    var selectsRealVideo = false
    /// Where the preview window starts (`--start S`); the app's default otherwise.
    var previewStart: Double?

    /// Fraction of the frames processed before `rendering` / `exporting` stall.
    static let stallFraction = 0.42

    /// Parsed once from the command line; `nil` without `--ui-demo`.
    static let current: UIDemo? = parse(CommandLine.arguments)

    static func parse(_ arguments: [String]) -> UIDemo? {
        guard let i = arguments.firstIndex(of: "--ui-demo"), i + 1 < arguments.count else { return nil }
        let rest = Array(arguments[(i + 1)...])
        // A plain path in argv makes AppKit treat it as a document to open at
        // launch, which keeps SwiftUI from opening the window: accept a file URL too.
        let video = rest[0].hasPrefix("file://") ? URL(string: rest[0]) : nil
        var demo = UIDemo(video: video ?? URL(filePath: rest[0]),
                          state: rest.count > 1 ? State(rawValue: rest[1]) ?? .loaded : .loaded)
        if let value = option("--appearance", in: rest) {
            demo.appearance = value == "light" ? .aqua : .darkAqua
        }
        demo.reduceTransparency = rest.contains("--reduce-transparency")
        demo.increaseContrast = rest.contains("--increase-contrast")
        demo.showsWarnings = rest.contains("--warnings")
        demo.selectsRealVideo = option("--style", in: rest) == "real"
        demo.previewStart = option("--start", in: rest).flatMap(Double.init)
        if let value = option("--size", in: rest) {
            let parts = value.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { demo.size = CGSize(width: parts[0], height: parts[1]) }
        }
        return demo
    }

    private static func option(_ name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Its own temp directories, so a demo never touches the files of a
    /// normal running copy of the app.
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BiruVideoAIDemo", isDirectory: true)

    /// The model for this demo, with stalling engines where the state needs them.
    @MainActor
    func makeModel() -> AppModel {
        let files = PreviewFiles(directory: Self.directory.appendingPathComponent("preview", isDirectory: true))
        let defaults = ExportSettings.appDefaults
        let model = AppModel(
            previewFiles: files,
            previewUpscaler: state == .rendering
                ? StallingUpscaler(model: defaults.model, scale: defaults.scale.rawValue) : nil,
            exportUpscaler: state == .exporting || state == .exportingReady
                ? StallingUpscaler(model: defaults.model, scale: defaults.scale.rawValue) : nil)
        model.postsNotifications = false
        return model
    }

    /// Drives `model` into the state, then reports the window number.
    @MainActor
    func run(_ model: AppModel) async {
        if let appearance { NSApp.appearance = NSAppearance(named: appearance) }
        try? FileManager.default.removeItem(at: Self.directory)
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let window = await mainWindow()
        window?.setContentSize(size)
        window?.center()
        // An inactive window draws its controls greyed out: capture it active.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)

        if state != .empty {
            await model.open(video)
            if let error = model.inputError { return fail(error) }
            if let previewStart {
                model.previewStart = previewStart
                try? await Task.sleep(for: .seconds(1))  // the stage frame follows
            }
        }
        switch state {
        case .empty, .loaded:
            break
        case .rendering:
            model.renderPreview()
            await wait { if case let .rendering(f) = model.previewState { f >= Self.stallFraction } else { true } }
            StallingUpscaler.stalled.store(true, ordering: .relaxed)
            try? await Task.sleep(for: .seconds(1))  // frames in flight land
        case .ready:
            model.renderPreview()
            await wait { !model.previewState.isRendering }
            if case let .failed(message) = model.previewState { return fail(message) }
            try? await Task.sleep(for: .seconds(2))  // the players start
        case .exporting, .exportingReady, .done:
            if state == .exportingReady {
                model.renderPreview()
                await wait { !model.previewState.isRendering }
                if case let .failed(message) = model.previewState { return fail(message) }
                try? await Task.sleep(for: .seconds(1.5))  // the players start
            }
            let name = video.deletingPathExtension().lastPathComponent + "_IA.mp4"
            model.export(to: Self.directory.appendingPathComponent(name))
            if state != .done {
                await wait { (model.progress?.fraction ?? 0) >= Self.stallFraction || !model.isExporting }
                StallingUpscaler.stalled.store(true, ordering: .relaxed)
                try? await Task.sleep(for: .seconds(1))  // frames in flight land
            } else {
                await wait { !model.isExporting }
                if let error = model.exportError { return fail(error) }
                // The pipeline's own wording for a skipped audio track.
                if showsWarnings { model.exportWarnings = ["Se omitió una pista de audio que no se pudo convertir."] }
                if selectsRealVideo { model.settings.model = .generalMedium }
            }
        }
        // Long states give other apps time to take the focus back.
        if !NSApp.isActive {
            NSApp.activate()
            (await mainWindow())?.makeKeyAndOrderFront(nil)
        }
        try? await Task.sleep(for: .milliseconds(800))  // animations settle
        let number = (await mainWindow())?.windowNumber ?? 0
        print("UIDEMO window=\(number) state=\(state.rawValue) pid=\(getpid()) active=\(NSApp.isActive)")
        fflush(stdout)
    }

    @MainActor
    private func mainWindow() async -> NSWindow? {
        for _ in 0..<100 {
            if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) { return window }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    @MainActor
    private func wait(_ condition: () -> Bool) async {
        while !condition() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func fail(_ message: String) {
        print("UIDEMO error: \(message)")
        fflush(stdout)
    }
}

/// The real Core ML upscaler, which stops for good once the demo sets
/// `stalled` (when the job has reached the fraction it wants to show), so a
/// render or an export stays still for a capture. Demo only.
final class StallingUpscaler: FrameUpscaler, @unchecked Sendable {
    let factor: Int
    private let model: UpscaleModel
    private let lock = NSLock()
    private var base: CoreMLUpscaler?
    static let stalled = Atomic<Bool>(false)

    init(model: UpscaleModel, scale: Int) {
        self.model = model
        factor = scale
    }

    func upscale(_ src: CVPixelBuffer) throws -> CVPixelBuffer {
        let upscaler = try lock.withLock { () throws -> CoreMLUpscaler in
            if let base { return base }
            let made = try CoreMLUpscaler(model: model, outputScale: factor)
            base = made
            return made
        }
        // Hold still until the demo process is killed.
        while Self.stalled.load(ordering: .relaxed) { Thread.sleep(forTimeInterval: 1) }
        return try upscaler.upscale(src)
    }
}

extension View {
    /// The demo's process-local accessibility overrides. Without them the
    /// system settings flow through untouched.
    @ViewBuilder func uiDemoEnvironment(_ demo: UIDemo?) -> some View {
        switch (demo?.reduceTransparency ?? false, demo?.increaseContrast ?? false) {
        case (false, false): self
        case (true, false): environment(\._accessibilityReduceTransparency, true)
        case (false, true): environment(\._colorSchemeContrast, .increased)
        case (true, true):
            environment(\._accessibilityReduceTransparency, true).environment(\._colorSchemeContrast, .increased)
        }
    }
}
