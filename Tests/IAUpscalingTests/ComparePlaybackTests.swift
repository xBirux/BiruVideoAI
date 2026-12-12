import AVFoundation
import Foundation
import Testing
@testable import IAUpscaling

@Suite struct CompareGeometryTests {
    @Test func fitsTheAspectCentred() {
        let wide = CompareGeometry.fitRect(aspect: CGSize(width: 1920, height: 1080), in: CGSize(width: 1000, height: 1000))
        #expect(close(wide, CGRect(x: 0, y: 218.75, width: 1000, height: 562.5)))
        let tall = CompareGeometry.fitRect(aspect: CGSize(width: 1080, height: 1920), in: CGSize(width: 1000, height: 960))
        #expect(close(tall, CGRect(x: 230, y: 0, width: 540, height: 960)))
        #expect(CompareGeometry.fitRect(aspect: nil, in: CGSize(width: 10, height: 10)) == .zero)
        #expect(CompareGeometry.fitRect(aspect: CGSize(width: 16, height: 9), in: .zero) == .zero)
    }

    private func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1e-6 && abs(a.minY - b.minY) < 1e-6
            && abs(a.width - b.width) < 1e-6 && abs(a.height - b.height) < 1e-6
    }
}

/// Plays a real original window and a "processed" clip of another size and
/// frame rate through `ComparePlayback`, and reads both timebases at the same
/// host instant while they play, across several loops.
@MainActor @Suite struct ComparePlaybackTests {
    @Test func playersStayInSyncAcrossLoops() async throws {
        let source = try await TestClip.make(width: 160, height: 96, fps: 24, seconds: 6)
        let processed = try await TestClip.make(width: 320, height: 192, fps: 30, seconds: 2)
        let range = CMTimeRange(start: CMTime(value: 48, timescale: 24), duration: CMTime(value: 48, timescale: 24))
        let playback = ComparePlayback(source: source, sourceRange: range, processed: processed)
        defer { playback.stop() }
        #expect(playback.original.isMuted)
        #expect(!playback.processed.isMuted)
        #expect(!playback.original.automaticallyWaitsToMinimizeStalling)
        #expect(!playback.processed.automaticallyWaitsToMinimizeStalling)

        await playback.start()
        #expect(playback.failure == nil)
        // Both pictures are fit into the original's aspect.
        #expect(playback.videoSize == CGSize(width: 160, height: 96))

        var drifts: [Int: [Double]] = [:]
        let deadline = ContinuousClock.now + .seconds(15)
        while playback.loops < 3, ContinuousClock.now < deadline {
            if playback.original.rate == 1, playback.processed.rate == 1, let drift = playback.drift() {
                drifts[playback.loops, default: []].append(drift)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(playback.loops >= 3)
        let all = drifts.values.flatMap { $0 }
        let worst = all.map(abs).max() ?? .infinity
        print("ComparePlayback drift: \(all.count) samples over loops \(drifts.keys.sorted()), "
              + String(format: "worst %.6f s (one frame = %.4f s)", worst, 1.0 / 30))
        #expect(drifts.keys.count >= 3)  // sampled in the first pass and after loops
        #expect(worst < 1.0 / 30)
    }

    /// `isPlaying` turns on only when both players actually start.
    @Test func aStartThatCannotHappenLeavesItPaused() async throws {
        let source = try await TestClip.make(fps: 24, seconds: 2)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID()).mp4")
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 48, timescale: 24))
        let playback = ComparePlayback(source: source, sourceRange: range, processed: missing)
        defer { playback.stop() }
        await playback.play(from: .zero)
        #expect(!playback.isPlaying)
        #expect(playback.original.rate == 0 && playback.processed.rate == 0)
        await playback.start()
        #expect(playback.failure != nil)
        #expect(!playback.isPlaying)
    }

    @Test func isPlayingTurnsOnOnlyOnceStarted() async throws {
        let source = try await TestClip.make(fps: 24, seconds: 4)
        let processed = try await TestClip.make(fps: 24, seconds: 2)
        let range = CMTimeRange(start: CMTime(value: 24, timescale: 24), duration: CMTime(value: 48, timescale: 24))
        let playback = ComparePlayback(source: source, sourceRange: range, processed: processed)
        defer { playback.stop() }
        #expect(!playback.isPlaying)
        await playback.start()
        #expect(playback.isPlaying)
        #expect(playback.original.rate == 1 && playback.processed.rate == 1)
    }

    /// During an export: paused, no loop restart, no play; clearing the flag
    /// leaves it paused until the user plays.
    @Test func suspendingPausesAndBlocksLoopsUntilPlayedAgain() async throws {
        let source = try await TestClip.make(fps: 24, seconds: 3)
        let processed = try await TestClip.make(fps: 24, seconds: 1)
        let range = CMTimeRange(start: CMTime(value: 24, timescale: 24), duration: CMTime(value: 24, timescale: 24))
        let playback = ComparePlayback(source: source, sourceRange: range, processed: processed)
        defer { playback.stop() }
        await playback.start()
        #expect(playback.isPlaying)

        playback.isSuspended = true
        #expect(!playback.isPlaying)
        // `pause()` reaches the items' timebases asynchronously (measured:
        // 1–7 ms), so wait for it, bounded.
        #expect(await stopsWithin(.seconds(1), playback))
        playback.togglePlayback()
        await playback.play(from: .zero)
        let loops = playback.loops
        let time = playback.processed.currentTime()
        try await Task.sleep(for: .milliseconds(1500))  // longer than the 1 s clip
        #expect(!playback.isPlaying)
        #expect(playback.loops == loops)
        #expect(clocksStopped(playback))
        #expect(playback.processed.currentTime() == time)

        playback.isSuspended = false
        #expect(!playback.isPlaying)  // not auto-resumed
        await playback.play(from: .zero)
        #expect(playback.isPlaying)
    }

    /// Both items' timebases stand still. (`AVPlayer.rate` can read 1 after a
    /// pause that lands before a scheduled host-time start; the timebase is
    /// what drives the picture.)
    private func clocksStopped(_ playback: ComparePlayback) -> Bool {
        [playback.original, playback.processed].allSatisfy { player in
            player.timeControlStatus == .paused
                && (player.currentItem?.timebase.map { CMTimebaseGetRate($0) } ?? 0) == 0
        }
    }

    /// Polls `clocksStopped` every 5 ms for up to `timeout`.
    private func stopsWithin(_ timeout: Duration, _ playback: ComparePlayback) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !clocksStopped(playback) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    @Test func pauseAndResumeRealign() async throws {
        let source = try await TestClip.make(fps: 24, seconds: 4)
        let processed = try await TestClip.make(fps: 24, seconds: 2)
        let range = CMTimeRange(start: CMTime(value: 24, timescale: 24), duration: CMTime(value: 48, timescale: 24))
        let playback = ComparePlayback(source: source, sourceRange: range, processed: processed)
        defer { playback.stop() }
        await playback.start()
        try await Task.sleep(for: .milliseconds(400))
        playback.togglePlayback()
        #expect(!playback.isPlaying)
        #expect(playback.original.rate == 0 && playback.processed.rate == 0)
        // Knock the original off by half a second while paused.
        await playback.original.seek(to: range.start + CMTime(value: 1, timescale: 2),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
        playback.togglePlayback()
        try await Task.sleep(for: .milliseconds(300))
        #expect(playback.isPlaying)
        let drift = try #require(playback.drift())
        #expect(abs(drift) < 1.0 / 24)
    }
}
