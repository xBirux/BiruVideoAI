import AVFoundation
import Foundation
import Testing
@testable import IAUpscaling
import UpscaleCore

/// The preview state machine on real (synthetic) files. Settings use scale
/// `.off` and original frames unless a test needs a slow render, so no Core ML
/// model is loaded.
@MainActor @Suite struct AppModelPreviewTests {
    private func model(upscaler: (any FrameUpscaler)? = nil) -> AppModel {
        let model = AppModel(previewFiles: TestClip.previewFiles(), previewUpscaler: upscaler)
        model.settings.scale = .off
        return model
    }

    /// Polls `condition` every 10 ms for up to `timeout`.
    private func waitUntil(_ timeout: Duration = .seconds(30), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestClip.Failure(message: "timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func waitForEnd(of model: AppModel) async throws {
        try await waitUntil { !model.previewState.isRendering }
        await model.waitForPreviews()
    }

    @Test func openSetsTheDefaultWindowAndTheStageFrame() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 30))
        #expect(model.previewStart == 3)
        #expect(model.previewDuration == 20)
        #expect(model.previewState == .idle)
        #expect(model.stageFrame != nil)
        #expect(model.estimatedExportDuration == nil)
        model.previewStart = 25
        #expect(model.previewStart == 10)  // clamped: the window ends at 30 s
        // A longer video starts at 10 % too (the old 10 s cap would give 10).
        await model.open(try await TestClip.make(fps: 4, seconds: 150))
        #expect(model.previewStart == 15)
        #expect(model.stageFrameSeconds == 15)
    }

    @Test func aFrameThatCannotBeReadClearsTheStage() async throws {
        let model = model()
        let url = try await TestClip.make(seconds: 30)
        await model.open(url)
        #expect(model.stageFrame != nil)
        try FileManager.default.removeItem(at: url)
        model.previewStart = 8
        try await waitUntil { model.stageError != nil }
        // No older frame left under the new position.
        #expect(model.stageFrame == nil)
        #expect(model.stageFrameSeconds == nil)
    }

    /// Every render holds a `ProcessInfo` activity until it ends, whatever
    /// the ending: success, cancel, replace, failure, quit.
    @Test func aRenderHoldsAnActivityUntilItEnds() async throws {
        let model = model(upscaler: SlowX2Upscaler(delay: .milliseconds(5)))
        model.settings.scale = .x2
        await model.open(try await TestClip.make(seconds: 4))
        #expect(model.previewActivityCount == 0)
        model.renderPreview()
        #expect(model.previewActivityCount == 1)
        try await waitForEnd(of: model)  // success
        #expect(model.previewState.isReady)
        #expect(model.previewActivityCount == 0)

        model.cancelPreview()
        model.renderPreview()
        model.renderPreview()  // replace
        model.cancelPreview()  // cancel
        await model.waitForPreviews()
        #expect(model.previewActivityCount == 0)

        model.renderPreview()
        await model.discardPreviews()  // quit
        #expect(model.previewActivityCount == 0)

        let failing = self.model(upscaler: FailingX2Upscaler())
        failing.settings.scale = .x2
        await failing.open(try await TestClip.make(seconds: 2))
        failing.renderPreview()
        #expect(failing.previewActivityCount == 1)
        try await waitForEnd(of: failing)
        #expect(failing.previewState.failure != nil)
        #expect(failing.previewActivityCount == 0)
    }

    /// Starting an export keeps a ready comparison (the view pauses it while
    /// `isExporting`), so it can be played again afterwards.
    @Test func anExportKeepsTheReadyComparison() async throws {
        let model = model()
        let url = try await TestClip.make(seconds: 4)
        await model.open(url)
        model.renderPreview()
        try await waitForEnd(of: model)
        guard case let .ready(clipURL, _) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        model.export(to: url.deletingLastPathComponent().appendingPathComponent("out.mp4"))
        #expect(model.isExporting)
        #expect(model.previewState.isReady)
        #expect(!model.canStartPreview)
        await model.waitForExport()
        #expect(model.exportedURL != nil)
        guard case let .ready(after, _) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        #expect(after == clipURL)
        #expect(FileManager.default.fileExists(atPath: clipURL.path(percentEncoded: false)))
        #expect(model.canStartPreview == false)  // still open: closed explicitly
    }

    @Test func renderGivesAReadyClipTheExportedWindowAndAnEstimate() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 30))
        model.previewStart = 25  // → 10
        model.renderPreview()
        #expect(model.previewState.isRendering)
        try await waitForEnd(of: model)

        guard case let .ready(clipURL, range) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        #expect(range.start.seconds == 10)
        #expect(abs(range.end.seconds - 30) < 0.05)
        #expect(FileManager.default.fileExists(atPath: clipURL.path(percentEncoded: false)))
        #expect(model.previewFiles.contents().map(\.lastPathComponent) == [clipURL.lastPathComponent])
        #expect(try await TestClip.frameCount(clipURL) == 480)
        #expect(model.measuredSpeed != nil)
        #expect(model.estimatedExportDuration != nil)
    }

    @Test func aRawWindowPastTheEndIsClampedByThePipeline() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 30))
        model.renderPreview(window: CMTimeRange(start: CMTime(value: 25, timescale: 1),
                                                duration: CMTime(value: 20, timescale: 1)))
        try await waitForEnd(of: model)
        guard case let .ready(clipURL, range) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        // The exported window as the pipeline read it, not the request.
        #expect(range.start.seconds == 25)
        #expect(abs(range.end.seconds - 30) < 0.05)
        #expect(try await TestClip.frameCount(clipURL) == 120)
        #expect(model.measuredSpeed != nil)
    }

    @Test func aShortVideoIsPreviewedEntirely() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 4))
        #expect(model.previewStart == 0)
        #expect(model.previewDuration == 4)
        model.renderPreview()
        try await waitForEnd(of: model)
        guard case let .ready(clipURL, range) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        #expect(range.start == .zero)
        #expect(abs(range.duration.seconds - 4) < 0.05)
        #expect(try await TestClip.frameCount(clipURL) == 96)
    }

    @Test func aSettingsChangeDeletesTheReadyClipAndTheEstimate() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 6))
        model.renderPreview()
        try await waitForEnd(of: model)
        guard case let .ready(clipURL, _) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        model.settings.quality = .max
        #expect(model.previewState == .idle)
        #expect(!FileManager.default.fileExists(atPath: clipURL.path(percentEncoded: false)))
        #expect(model.estimatedExportDuration == nil)
        #expect(model.previewFiles.contents().isEmpty)
    }

    @Test func movingTheWindowDeletesTheClipButKeepsTheMeasuredSpeed() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 30))
        model.renderPreview()
        try await waitForEnd(of: model)
        #expect(model.estimatedExportDuration != nil)
        model.previewStart = 0
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
        // The speed belongs to the settings, not to the window position.
        #expect(model.estimatedExportDuration != nil)
    }

    /// A long first frame (as when Core ML loads the model) must not slow the
    /// estimate down: it measures the steady rate after warm-up.
    @Test func theMeasuredSpeedLeavesOutTheStartUpCost() async throws {
        let model = model(upscaler: SlowStartX2Upscaler(first: .milliseconds(2500), rest: .milliseconds(10)))
        model.settings.scale = .x2
        model.settings.dedupe = false
        await model.open(try await TestClip.make(seconds: 8))
        let clock = ContinuousClock()
        let started = clock.now
        model.renderPreview()
        try await waitForEnd(of: model)
        let wall = clock.now - started
        guard case let .ready(_, range) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        let speed = try #require(model.measuredSpeed)
        let wallSeconds = Double(wall.components.seconds) + Double(wall.components.attoseconds) * 1e-18
        let wallRate = range.duration.seconds * 24 / wallSeconds
        print(String(format: "steady %.1f fps vs whole render %.1f fps", speed.sourceFramesPerSecond, wallRate))
        // 192 frames: a few seconds at steady state plus the 2.5 s start.
        #expect(speed.sourceFramesPerSecond > wallRate * 1.4)
    }

    @Test func aSettingsChangeMidRenderCancelsAndLeavesNoFiles() async throws {
        let model = model(upscaler: SlowX2Upscaler())
        model.settings.scale = .x2
        await model.open(try await TestClip.make(seconds: 30))
        model.renderPreview()
        try await waitUntil {
            if case let .rendering(fraction) = model.previewState { fraction > 0 } else { false }
        }
        #expect(!model.previewFiles.contents().isEmpty)  // the `.partial` is being written
        model.settings.dedupe.toggle()
        #expect(model.previewState == .idle)
        await model.waitForPreviews()
        // A late progress report or the finished render must not revive it.
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
        #expect(model.estimatedExportDuration == nil)
    }

    @Test func cancelPreviewMidRenderLeavesNoFiles() async throws {
        let model = model(upscaler: SlowX2Upscaler())
        model.settings.scale = .x2
        await model.open(try await TestClip.make(seconds: 30))
        model.renderPreview()
        try await waitUntil {
            if case let .rendering(fraction) = model.previewState { fraction > 0 } else { false }
        }
        model.cancelPreview()
        #expect(model.previewState == .idle)
        await model.waitForPreviews()
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
    }

    @Test func aNewRenderReplacesTheRunningOne() async throws {
        let model = model(upscaler: SlowX2Upscaler(delay: .milliseconds(2)))
        model.settings.scale = .x2
        await model.open(try await TestClip.make(seconds: 6))
        model.renderPreview()
        model.renderPreview()
        try await waitForEnd(of: model)
        guard case let .ready(clipURL, _) = model.previewState else {
            Issue.record("state \(model.previewState)")
            return
        }
        #expect(model.previewFiles.contents().map(\.lastPathComponent) == [clipURL.lastPathComponent])
    }

    @Test func openingAnotherVideoDeletesThePreview() async throws {
        let model = model()
        await model.open(try await TestClip.make(seconds: 6))
        model.renderPreview()
        try await waitForEnd(of: model)
        await model.open(try await TestClip.make(seconds: 8))
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
        #expect(model.estimatedExportDuration == nil)
        #expect(model.previewDuration == 8)
    }

    @Test func discardPreviewsStopsTheRenderAndEmptiesTheDirectory() async throws {
        let model = model(upscaler: SlowX2Upscaler())
        model.settings.scale = .x2
        await model.open(try await TestClip.make(seconds: 30))
        model.renderPreview()
        try await waitUntil { !model.previewFiles.contents().isEmpty }
        await model.discardPreviews()
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
    }

    /// ⌘R and the button start a preview only from idle or failed: a ready
    /// comparison is closed explicitly first.
    @Test func startingAPreviewIsOfferedOnlyWhenNoneIsOpen() async throws {
        let model = model()
        #expect(!model.canStartPreview)  // no input
        #expect(!model.canMovePreviewWindow)
        await model.open(try await TestClip.make(seconds: 4))
        #expect(model.canStartPreview)
        #expect(!model.canMovePreviewWindow)  // the window is the whole video
        #expect(model.previewTitle == "Vista previa (4 s)")
        model.renderPreview()
        #expect(!model.canStartPreview)  // rendering
        try await waitForEnd(of: model)
        #expect(model.previewState.isReady)
        #expect(!model.canStartPreview)  // ready
        model.cancelPreview()
        #expect(model.canStartPreview)

        await model.open(try await TestClip.make(seconds: 30))
        #expect(model.canMovePreviewWindow)
        model.renderPreview()
        #expect(!model.canMovePreviewWindow)  // rendering
        try await waitForEnd(of: model)
        #expect(!model.canMovePreviewWindow)  // a comparison is open
        model.cancelPreview()
        #expect(model.canMovePreviewWindow)
    }

    @Test func aPlanErrorBlocksThePreview() async throws {
        let model = model()
        await model.open(try await TestClip.make(fps: 60, seconds: 1))
        #expect(model.canRenderPreview)
        model.settings.frameRate = .fps60  // not higher than the source's 60 fps
        #expect(!model.canRenderPreview)
        model.renderPreview()
        #expect(model.previewState == .idle)
        #expect(model.previewFiles.contents().isEmpty)
    }
}
