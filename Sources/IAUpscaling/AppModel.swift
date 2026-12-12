import AppKit
import CoreMedia
import Foundation
import Observation
import UpscaleCore

extension ExportSettings {
    /// Anime (Real-CUGAN, native 2×), 2×, frames unchanged, dedupe on, HEVC, Alta.
    static let appDefaults = ExportSettings(model: .anime, scale: .x2, frameRate: .original,
                                            dedupe: true, codec: .hevc, quality: .high)
}

/// The window's state. Thin over `UpscaleCore`: inspection, frame grabs,
/// preview renders and export all run off the main actor.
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
            // The preview and its measured speed belong to the old settings.
            if settings != oldValue {
                cancelPreview()
                measuredSpeed = nil
            }
        }
    }

    /// Live output plan for the current input and settings.
    var plan: Result<OutputPlan, PlanError>? {
        guard let input else { return nil }
        let settings = settings
        return Result { () throws(PlanError) in try settings.plan(for: input) }
    }

    // MARK: Preview

    /// Start of the preview window in seconds, clamped so the window lies in
    /// the video. Moving it discards the preview.
    var previewStart: Double {
        get { storedPreviewStart }
        set {
            let clamped = PreviewWindow.clampStart(newValue, total: inputSeconds, length: previewLength)
            guard clamped != storedPreviewStart else { return }
            storedPreviewStart = clamped
            cancelPreview()
            scheduleStageFrame(debounce: true)
        }
    }
    private var storedPreviewStart: Double = 0

    /// `min(20, input duration)`.
    var previewDuration: Double { PreviewWindow.duration(total: inputSeconds, length: previewLength) }

    private(set) var previewState: PreviewState = .idle

    /// The original frame at `previewStart` (debounced while the window moves),
    /// shown on the stage before a preview exists.
    private(set) var stageFrame: CGImage?
    /// The position `stageFrame` was read at (it lags `previewStart` while
    /// the window moves).
    private(set) var stageFrameSeconds: Double?
    /// Why the stage frame could not be read.
    private(set) var stageError: String?

    /// Speed of the last finished preview with the current input and settings.
    private(set) var measuredSpeed: PreviewSpeed?

    /// Time the full export should take, from the measured preview speed; `nil`
    /// without a measured preview.
    var estimatedExportDuration: Duration? {
        guard let input, let measuredSpeed else { return nil }
        return measuredSpeed.estimatedDuration(for: input)
    }

    /// A preview can be rendered (not while exporting, not for an invalid plan).
    var canRenderPreview: Bool {
        guard input != nil, !isExporting, case .success = plan else { return false }
        return true
    }

    /// "Vista previa (20 s)": the button and the menu item.
    var previewTitle: String { "Vista previa (\(AppFormat.seconds(previewDuration)))" }

    /// The "Vista previa" action is offered (button, ⌘R, the stage's hint and
    /// "Reintentar"): a preview can be rendered and none is rendering or open.
    /// A ready comparison is closed with "Cerrar comparación" first, so
    /// nothing discards it silently.
    var canStartPreview: Bool {
        canRenderPreview && previewState.allowsNewPreview
    }

    /// The timeline window can be moved: same rule as `canStartPreview` (no
    /// render running, no comparison open, not exporting), and the video is
    /// longer than the window.
    var canMovePreviewWindow: Bool {
        input != nil && !isExporting && previewState.allowsNewPreview && previewDuration < inputSeconds
    }

    /// Preview renders holding a `ProcessInfo` activity right now (tests).
    @ObservationIgnored private(set) var previewActivityCount = 0

    /// Window length (20 s; `--selftest-preview --seconds` changes it).
    @ObservationIgnored var previewLength = PreviewWindow.defaultLength
    @ObservationIgnored let previewFiles: PreviewFiles
    /// Tests and `--ui-demo` only: replace the real upscaler in preview
    /// renders and in exports.
    @ObservationIgnored private let previewUpscaler: (any FrameUpscaler)?
    @ObservationIgnored private let exportUpscaler: (any FrameUpscaler)?
    /// Off under `--ui-demo`, so captures never pop a system banner.
    @ObservationIgnored var postsNotifications = true
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var previewID: UUID?
    /// The clip of the current render or ready preview (deleted with it).
    @ObservationIgnored private var previewClipURL: URL?
    /// Every preview task not yet finished, cancelled ones included.
    @ObservationIgnored private var pendingPreviews: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stageTask: Task<Void, Never>?

    init(previewFiles: PreviewFiles = .standard, previewUpscaler: (any FrameUpscaler)? = nil,
         exportUpscaler: (any FrameUpscaler)? = nil) {
        self.previewFiles = previewFiles
        self.previewUpscaler = previewUpscaler
        self.exportUpscaler = exportUpscaler
    }

    private var inputSeconds: Double { max(input?.duration.seconds ?? 0, 0) }

    // MARK: Export

    private(set) var progress: ExportProgress?
    private(set) var isExporting = false
    private(set) var exportedURL: URL?
    /// Non-fatal notices of the last successful export (e.g. a skipped audio
    /// track). Set by the export; `--ui-demo` also sets it for its captures.
    var exportWarnings: [String] = []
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
        storedPreviewStart = PreviewWindow.defaultStart(total: inputSeconds, length: previewLength)
        scheduleStageFrame(debounce: false)
        await stageTask?.value
    }

    /// Shows an open panel and opens the chosen video.
    func chooseAndOpen() {
        guard !isExporting, let url = Panels.chooseVideo() else { return }
        Task { await open(url) }
    }

    private func resetOutputState() {
        cancelPreview()
        measuredSpeed = nil
        stageTask?.cancel()
        stageTask = nil
        stageFrame = nil
        stageFrameSeconds = nil
        stageError = nil
        storedPreviewStart = 0
        progress = nil
        exportedURL = nil
        exportWarnings = []
        exportError = nil
    }

    // MARK: - Preview

    /// Renders the preview window to a temp clip with the current settings,
    /// replacing (and deleting) any previous preview. `window` overrides the
    /// timeline window with a raw source range, which the pipeline clamps to
    /// the video (`--selftest-preview --start`); the ready state always
    /// carries the range the pipeline actually exported.
    func renderPreview(window: CMTimeRange? = nil) {
        guard canRenderPreview, let input else { return }
        cancelPreview()
        let clipURL: URL
        do {
            clipURL = try previewFiles.newClipURL()
        } catch {
            previewState = .failed("No se pudo crear el archivo temporal: \(Self.describe(error))")
            return
        }
        let id = UUID()
        let pipeline = VideoPipeline(
            input: input, settings: settings, destination: clipURL,
            range: window ?? PreviewWindow.range(start: previewStart, total: inputSeconds, length: previewLength,
                                                 timeScale: input.timeScale),
            upscaler: previewUpscaler)
        let files = previewFiles
        previewID = id
        previewClipURL = clipURL
        previewState = .rendering(fraction: 0)

        // Like the export: no App Nap or timer throttling while it renders,
        // which would slow it and inflate the estimate. Ended by the task
        // itself on every exit (success, failure, cancel, replace, quit).
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated],
                                                             reason: "Generando la vista previa")
        previewActivityCount += 1
        let task = Task {
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                previewActivityCount -= 1
            }
            let clock = ContinuousClock()
            let started = clock.now
            let samples = RenderSampleLog()
            do {
                _ = try await pipeline.run { [weak self] p in
                    let elapsed = clock.now - started
                    samples.append(RenderSample(elapsed: Double(elapsed.components.seconds)
                                                    + Double(elapsed.components.attoseconds) * 1e-18,
                                                fraction: p.fraction))
                    Task { @MainActor in
                        guard let self, self.previewID == id, self.previewState.isRendering else { return }
                        self.previewState = .rendering(fraction: min(max(p.fraction, 0), 1))
                    }
                }
                let wallTime = clock.now - started
                // Cancelled (settings, window or input changed) after the file was written.
                guard previewID == id, !Task.isCancelled, let range = pipeline.range else {
                    files.remove(clipURL)
                    return
                }
                previewState = .ready(clipURL: clipURL, range: range)
                measuredSpeed = PreviewSpeed(window: range, fps: input.fps, wallTime: wallTime, samples: samples.all)
            } catch {
                // The pipeline already deleted its `.partial`; make sure of it.
                files.remove(pipeline.temporaryURL)
                files.remove(clipURL)
                guard previewID == id, !(error is CancellationError) else { return }
                previewID = nil
                previewClipURL = nil
                previewState = .failed("No se pudo generar la vista previa: \(Self.describe(error))")
            }
        }
        previewTask = task
        pendingPreviews[id] = task
        Task {
            await task.value
            pendingPreviews[id] = nil
        }
    }

    /// Stops a running render and deletes the current preview clip (rendering
    /// or ready). The state goes back to `.idle`.
    func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewID = nil
        if let previewClipURL { previewFiles.remove(previewClipURL) }
        previewClipURL = nil
        if previewState != .idle { previewState = .idle }
    }

    /// Waits until every preview render started so far (cancelled ones
    /// included) has stopped and cleaned up after itself.
    func waitForPreviews() async {
        for task in Array(pendingPreviews.values) { await task.value }
    }

    /// On quit: cancel the preview, wait for its render to stop, empty the
    /// temp directory.
    func discardPreviews() async {
        cancelPreview()
        await waitForPreviews()
        previewFiles.clear()
    }

    /// Loads `stageFrame` for `previewStart`, after a short pause when the
    /// window is being dragged.
    private func scheduleStageFrame(debounce: Bool) {
        stageTask?.cancel()
        guard let input else { return }
        let seconds = previewStart
        stageTask = Task {
            if debounce {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
            }
            do {
                let frame = try await StageImage.frame(of: input, at: seconds)
                guard !Task.isCancelled, self.input == input, previewStart == seconds else { return }
                stageFrame = frame.image
                stageFrameSeconds = seconds
                stageError = nil
            } catch {
                guard !Task.isCancelled, self.input == input, previewStart == seconds else { return }
                // Never leave an older frame under the new position.
                stageFrame = nil
                stageFrameSeconds = nil
                stageError = "No se pudo leer el fotograma: \(Self.describe(error))"
            }
        }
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
        // Both would compete for the GPU; a finished preview stays.
        if previewState.isRendering { cancelPreview() }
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

        let notifies = postsNotifications
        if notifies { Task { await Notifier.requestAuthorization() } }
        let upscaler = exportUpscaler
        exportTask = Task {
            let pipeline = VideoPipeline(input: input, settings: settings, destination: destination,
                                         upscaler: upscaler)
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
                if notifies { await Notifier.postExportFinished(url) }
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

    /// Hides the last export's result (success with its warnings, or error).
    func dismissExportResult() {
        guard !isExporting else { return }
        exportedURL = nil
        exportWarnings = []
        exportError = nil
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
