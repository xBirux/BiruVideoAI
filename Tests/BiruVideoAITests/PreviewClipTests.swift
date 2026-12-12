import AVFoundation
import Foundation
import Testing
@testable import BiruVideoAI
import UpscaleCore

@Suite struct PreviewWindowTests {
    @Test func durationIsTwentySecondsOrTheWholeVideo() {
        #expect(PreviewWindow.duration(total: 60) == 20)
        #expect(PreviewWindow.duration(total: 20) == 20)
        #expect(PreviewWindow.duration(total: 7.5) == 7.5)
        #expect(PreviewWindow.duration(total: 0) == 0)
    }

    @Test func startIsClampedSoTheWindowEndsInTheVideo() {
        #expect(PreviewWindow.clampStart(50, total: 60) == 40)
        #expect(PreviewWindow.clampStart(12, total: 60) == 12)
        #expect(PreviewWindow.clampStart(-3, total: 60) == 0)
        #expect(PreviewWindow.clampStart(.nan, total: 60) == 0)
        // Shorter than the window: the window is the whole video.
        #expect(PreviewWindow.clampStart(4, total: 12) == 0)
    }

    @Test func defaultStartIsTenPercentClampedToTheEnd() {
        #expect(PreviewWindow.defaultStart(total: 60) == 6)
        // Long videos too: past the intro and logos, no 10 s cap.
        #expect(PreviewWindow.defaultStart(total: 200) == 20)
        #expect(PreviewWindow.defaultStart(total: 3600) == 360)
        // 10 % of 25 s is 2.5 s, which still leaves 20 s.
        #expect(PreviewWindow.defaultStart(total: 25) == 2.5)
        // 10 % of 21 s is 2.1 s, past the latest start (1 s).
        #expect(PreviewWindow.defaultStart(total: 21) == 1)
        #expect(PreviewWindow.defaultStart(total: 15) == 0)
    }

    @Test func rangeUsesTheTimescaleAndTheClampedStart() {
        let range = PreviewWindow.range(start: 55, total: 60, timeScale: 24)
        #expect(range.start == CMTime(value: 40 * 24, timescale: 24))
        #expect(range.duration == CMTime(value: 20 * 24, timescale: 24))
        let short = PreviewWindow.range(start: 3, total: 10, length: 20, timeScale: 600)
        #expect(short.start == .zero)
        #expect(short.duration.seconds == 10)
    }
}

@Suite struct PreviewSpeedTests {
    private func info(seconds: Double, fps: Double) -> InputInfo {
        InputInfo(url: URL(filePath: "/tmp/x.mp4"), width: 640, height: 360, fps: fps,
                  frameDuration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                  duration: CMTime(seconds: seconds, preferredTimescale: 600), audioTrackCount: 0,
                  isHDR: false, isInterlaced: false, transform: .identity)
    }

    @Test func sourceFramesPerWallSecond() throws {
        let window = CMTimeRange(start: CMTime(value: 10, timescale: 1), duration: CMTime(value: 20, timescale: 1))
        let speed = try #require(PreviewSpeed(window: window, fps: 24, wallTime: .seconds(10)))
        #expect(speed.sourceFramesPerSecond == 48)
        // 600 s × 24 fps = 14 400 source frames at 48 per second: 300 s.
        #expect(speed.estimatedDuration(for: info(seconds: 600, fps: 24)) == .seconds(300))
    }

    @Test func subSecondWallTimeCounts() throws {
        let window = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1))
        let speed = try #require(PreviewSpeed(window: window, fps: 25, wallTime: .milliseconds(500)))
        #expect(speed.sourceFramesPerSecond == 100)
    }

    /// 2 s of model load and setup before the first frame, 4 s of steady
    /// rendering from 10 % to 90 %, then the flush and `finishWriting`.
    @Test func theEstimateUsesTheSteadyStateRateNotTheFixedOverhead() throws {
        let window = CMTimeRange(start: .zero, duration: CMTime(value: 20, timescale: 1))  // 480 frames
        var samples = [RenderSample(elapsed: 2.0, fraction: 0.01), RenderSample(elapsed: 2.3, fraction: 0.05)]
        for i in 0...8 {  // 0.1 … 0.9, one every 0.5 s
            samples.append(RenderSample(elapsed: 2.5 + 0.5 * Double(i), fraction: 0.1 + 0.1 * Double(i)))
        }
        samples.append(RenderSample(elapsed: 7.4, fraction: 1))
        let speed = try #require(PreviewSpeed(window: window, fps: 24, wallTime: .milliseconds(7400), samples: samples))
        // 0.8 of 480 frames in 4 s: 96 fps (the wall time would give 64.9).
        #expect(abs(speed.sourceFramesPerSecond - 96) < 1e-9)
        // Out of order (main-actor hops) changes nothing.
        let shuffled = try #require(PreviewSpeed(window: window, fps: 24, wallTime: .milliseconds(7400),
                                                 samples: samples.reversed()))
        #expect(abs(shuffled.sourceFramesPerSecond - 96) < 1e-9)
    }

    @Test func tooFewReportsFallBackToTheWallTime() throws {
        let window = CMTimeRange(start: .zero, duration: CMTime(value: 2, timescale: 1))  // 48 frames
        // A fast render: one report, then the final one.
        let samples = [RenderSample(elapsed: 0.2, fraction: 0.02), RenderSample(elapsed: 0.5, fraction: 1)]
        let speed = try #require(PreviewSpeed(window: window, fps: 24, wallTime: .milliseconds(500), samples: samples))
        #expect(abs(speed.sourceFramesPerSecond - 96) < 1e-9)
        // Reports spanning too little of the window, or too little time.
        #expect(PreviewSpeed.steadyFractionPerSecond([RenderSample(elapsed: 1, fraction: 0.1),
                                                      RenderSample(elapsed: 3, fraction: 0.3)]) == nil)
        #expect(PreviewSpeed.steadyFractionPerSecond([RenderSample(elapsed: 1, fraction: 0.1),
                                                      RenderSample(elapsed: 1.1, fraction: 0.9)]) == nil)
        #expect(PreviewSpeed.steadyFractionPerSecond([]) == nil)
    }

    @Test func nothingMeasuredGivesNoSpeed() {
        let empty = CMTimeRange(start: .zero, duration: .zero)
        #expect(PreviewSpeed(window: empty, fps: 24, wallTime: .seconds(1)) == nil)
        let window = CMTimeRange(start: .zero, duration: CMTime(value: 20, timescale: 1))
        #expect(PreviewSpeed(window: window, fps: 24, wallTime: .zero) == nil)
    }
}

@Suite struct PreviewFilesTests {
    @Test func clipsAreNamedInTheDirectoryAndClearedTogether() throws {
        let files = TestClip.previewFiles()
        let a = try files.newClipURL(), b = try files.newClipURL()
        #expect(a != b)
        #expect(a.deletingLastPathComponent().standardizedFileURL == files.directory.standardizedFileURL)
        #expect(a.lastPathComponent.hasPrefix("preview-") && a.pathExtension == "mp4")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        try Data([3]).write(to: files.directory.appendingPathComponent("preview-x.partial.mp4"))
        files.remove(a)
        files.remove(a)  // twice: no error
        #expect(files.contents().count == 2)
        files.clear()
        #expect(files.contents().isEmpty)
        try? FileManager.default.removeItem(at: files.directory)
        files.clear()  // missing directory: no error
    }
}
