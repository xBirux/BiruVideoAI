import AppKit
import Foundation
import Observation
import UpscaleCore

extension ExportSettings {
    /// Anime (Real-CUGAN, native 2×), 2×, frames unchanged, dedupe on, HEVC, Alta.
    static let appDefaults = ExportSettings(model: .anime, scale: .x2, frameRate: .original,
                                            dedupe: true, codec: .hevc, quality: .high)
}

/// The window's state. Thin over `UpscaleCore`: inspection, frame grabs,
/// preview upscaling and export all run off the main actor.
@Observable @MainActor
final class AppModel {
    // MARK: Input

    private(set) var input: InputInfo?
    /// Why the last file could not be opened.
    private(set) var inputError: String?
    private(set) var isOpening = false
    private var openGeneration = 0

    // MARK: Settings

    var settings = ExportSettings.appDefaults {
        didSet {
            if settings.model != oldValue.model { settings.applyModelDefaults(previous: oldValue.model) }
            if settings.model != oldValue.model || settings.scale != oldValue.scale { discardAfter() }
        }
    }

    /// Live output plan for the current input and settings.
    var plan: Result<OutputPlan, PlanError>? {
        guard let input else { return nil }
        let settings = settings
        return Result { () throws(PlanError) in try settings.plan(for: input) }
    }

    // MARK: Preview

    /// Preview position in seconds.
    var previewTime: Double = 0 {
        didSet { if previewTime != afterKey?.time { discardAfter() } }
    }
    private(set) var before: CGImage?
    private(set) var after: CGImage?
    private(set) var isPreviewing = false
    private(set) var previewError: String?
    private var beforeKey: FrameKey?
    private var afterKey: PreviewKey?
    @ObservationIgnored private let renderer = PreviewRenderer()

    /// The preview can run (a 4× preview of a source beyond 8K output is refused).
    var canPreview: Bool {
        guard input != nil, !isPreviewing, !isExporting else { return false }
        if case .failure(.tooLarge) = plan { return false }
        return true
    }

    // MARK: Export

    private(set) var progress: ExportProgress?
    private(set) var isExporting = false
    private(set) var exportedURL: URL?
    /// Non-fatal notices of the last successful export (e.g. a skipped audio track).
    private(set) var exportWarnings: [String] = []
    private(set) var exportError: String?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var exportID: UUID?
    /// Keeps the Mac awake (and the app out of App Nap) while exporting.
    @ObservationIgnored private var exportActivity: (any NSObjectProtocol)?

    var canExport: Bool {
        guard input != nil, !isExporting, case .success = plan else { return false }
        return true
    }

    // MARK: - Opening

    func open(_ url: URL) async {
        guard !isExporting else { return }
        openGeneration += 1
        let generation = openGeneration
        isOpening = true
        inputError = nil
        defer { if generation == openGeneration { isOpening = false } }

        let info: InputInfo
        do {
            info = try await InputInspector.inspect(url)
        } catch {
            guard generation == openGeneration else { return }
            input = nil
            resetOutputState()
            inputError = error.errorDescription
            return
        }
        guard generation == openGeneration, !isExporting else { return }

        input = info
        resetOutputState()
        if settings.frameRate != .original, settings.frameRate.outputRate(source: info.fps) == nil {
            settings.frameRate = .original
        }
        previewTime = Self.initialPreviewTime(for: info)
        await loadBeforeFrame()
    }

    /// Shows an open panel and opens the chosen video.
    func chooseAndOpen() {
        guard !isExporting, let url = Panels.chooseVideo() else { return }
        Task { await open(url) }
    }

    private func resetOutputState() {
        before = nil
        after = nil
        beforeKey = nil
        afterKey = nil
        previewError = nil
        progress = nil
        exportedURL = nil
        exportWarnings = []
        exportError = nil
    }

    /// 10 % into the clip (the first frame is often black), at most 10 s.
    private static func initialPreviewTime(for info: InputInfo) -> Double {
        let duration = max(info.duration.seconds, 0)
        return min(duration * 0.1, 10)
    }

    // MARK: - Preview

    /// Loads the original frame at `previewTime` for the "before" side.
    func loadBeforeFrame() async {
        guard let input else { return }
        let key = FrameKey(url: input.url, time: previewTime)
        guard key != beforeKey else { return }
        do {
            let frame = try await PreviewRenderer.frame(of: input, at: key.time)
            guard currentFrameKey == key else { return }
            before = frame.image
            beforeKey = key
            previewError = nil
        } catch {
            guard currentFrameKey == key else { return }
            previewError = "No se pudo leer el fotograma: \(Self.describe(error))"
        }
    }

    /// Upscales the frame at `previewTime` with the current model and scale.
    func generatePreview() async {
        guard let input, canPreview else { return }
        let key = PreviewKey(frame: FrameKey(url: input.url, time: previewTime),
                             model: settings.model, scale: settings.scale)
        isPreviewing = true
        previewError = nil
        defer { isPreviewing = false }
        do {
            let result = try await renderer.render(input, at: key.frame.time, model: key.model, scale: key.scale)
            // Settings or position changed while rendering: the result is stale.
            guard currentPreviewKey == key else { return }
            before = result.before.image
            beforeKey = key.frame
            // With scale "No" the after side is the original itself.
            after = result.after?.image ?? result.before.image
            afterKey = key
        } catch {
            guard currentPreviewKey == key else { return }
            previewError = "No se pudo generar la vista previa: \(Self.describe(error))"
        }
    }

    private var currentFrameKey: FrameKey? {
        input.map { FrameKey(url: $0.url, time: previewTime) }
    }

    private var currentPreviewKey: PreviewKey? {
        currentFrameKey.map { PreviewKey(frame: $0, model: settings.model, scale: settings.scale) }
    }

    private func discardAfter() {
        if after != nil { after = nil }
        afterKey = nil
    }

    // MARK: - Export

    /// Shows a save panel and exports there.
    func chooseDestinationAndExport() {
        guard canExport, let input, let url = Panels.chooseDestination(for: input.url) else { return }
        export(to: url)
    }

    func export(to destination: URL) {
        guard canExport, let input else { return }
        guard destination.standardizedFileURL != input.url.standardizedFileURL else {
            exportError = "Elige un nombre distinto del vídeo original."
            return
        }
        let settings = settings
        let id = UUID()
        exportID = id
        isExporting = true
        progress = ExportProgress(fraction: 0, framesPerSecond: 0, remaining: nil)
        exportedURL = nil
        exportWarnings = []
        exportError = nil
        exportActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Exportando vídeo")

        Task { await Notifier.requestAuthorization() }
        exportTask = Task {
            let pipeline = VideoPipeline(input: input, settings: settings, destination: destination)
            do {
                let url = try await pipeline.run { [weak self] p in
                    Task { @MainActor in
                        guard let self, self.exportID == id else { return }
                        self.progress = p
                    }
                }
                finishExport()
                exportedURL = url
                exportWarnings = await pipeline.warnings
                await Notifier.postExportFinished(url)
            } catch is CancellationError {
                finishExport()
            } catch {
                finishExport()
                exportError = "No se pudo exportar: \(Self.describe(error))"
            }
        }
    }

    func cancel() {
        exportTask?.cancel()
    }

    /// Waits until the running export (if any) has stopped.
    func waitForExport() async {
        await exportTask?.value
    }

    /// Every end of an export (success, error, cancel) comes through here.
    private func finishExport() {
        if let exportActivity { ProcessInfo.processInfo.endActivity(exportActivity) }
        exportActivity = nil
        exportID = nil
        exportTask = nil
        isExporting = false
        progress = nil
    }

    // MARK: - Helpers

    nonisolated static func describe(_ error: any Error) -> String {
        switch error {
        case let error as LocalizedError where error.errorDescription != nil:
            error.errorDescription!
        case is ModelCatalogError:
            "No se encontró el modelo de IA en la app. Vuelve a instalarla."
        case let error as UpscalerError:
            "Error interno del reescalador (\(error.description))."
        default:
            error.localizedDescription
        }
    }
}

private struct FrameKey: Equatable {
    let url: URL
    let time: Double
}

private struct PreviewKey: Equatable {
    let frame: FrameKey
    let model: UpscaleModel
    let scale: ScaleOption

    var time: Double { frame.time }
}
