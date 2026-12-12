import AVFoundation
import Observation

/// Two players driven as one. Every start (first play, resume, each loop)
/// pauses both, seeks both exactly, prerolls both and starts both with
/// `setRate(_:time:atHostTime:)` at the same host-clock instant, so they
/// cannot drift apart across loops.
@Observable @MainActor
final class ComparePlayback {
    let original: AVPlayer
    let processed: AVPlayer
    let sourceRange: CMTimeRange

    private(set) var isPlaying = false
    /// While true (an export runs) both players stay paused: no play, no
    /// loop restart. Clearing it does not resume; the user does.
    var isSuspended = false {
        didSet { if isSuspended, !oldValue { pause() } }
    }
    /// The original's presented size (orientation and pixel aspect applied):
    /// both pictures are fit into its aspect.
    private(set) var videoSize: CGSize?
    private(set) var failure: String?
    /// Completed loops (for tests).
    private(set) var loops = 0

    /// Lead time between scheduling the shared start and the start itself.
    static let startLead = CMTime(value: 1, timescale: 20)

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var sizeObservation: NSKeyValueObservation?

    /// A playback dropped without `stop()` (e.g. a view torn down mid-start)
    /// still removes its observers.
    isolated deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        sizeObservation?.invalidate()
    }

    init(source: URL, sourceRange: CMTimeRange, processed: URL) {
        self.sourceRange = sourceRange
        let originalItem = AVPlayerItem(url: source)
        originalItem.forwardPlaybackEndTime = sourceRange.end
        let processedItem = AVPlayerItem(url: processed)
        original = AVPlayer(playerItem: originalItem)
        self.processed = AVPlayer(playerItem: processedItem)
        original.isMuted = true
        for player in [original, self.processed] {
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .pause
        }
        // The processed clip carries the sound: its end is the loop point.
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: processedItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.loopAround() }
        }
        sizeObservation = originalItem.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor in
                guard let self, size.width > 0, size.height > 0 else { return }
                self.videoSize = size
            }
        }
    }

    /// Waits for both items, then plays from the start of the window.
    func start() async {
        let generation = generation
        while true {
            let statuses = [original.currentItem?.status, processed.currentItem?.status]
            if statuses.allSatisfy({ $0 == .readyToPlay }) { break }
            if statuses.contains(where: { $0 == .failed || $0 == nil }) {
                failure = "No se pudo reproducir la vista previa."
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
            guard generation == self.generation, !Task.isCancelled else { return }
        }
        if videoSize == nil {
            let size = original.currentItem?.presentationSize ?? .zero
            if size.width > 0, size.height > 0 { videoSize = size }
        }
        await play(from: .zero)
    }

    func togglePlayback() {
        if isPlaying { pause() } else if !isSuspended { Task { await play(from: processed.currentTime()) } }
    }

    func pause() {
        generation += 1
        isPlaying = false
        original.pause()
        processed.pause()
    }

    /// Releases both items; the object is unusable afterwards.
    func stop() {
        pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        original.replaceCurrentItem(with: nil)
        processed.replaceCurrentItem(with: nil)
    }

    /// Plays both from `offset` into the window (processed time `offset` =
    /// source time `sourceRange.start + offset`). `isPlaying` turns true only
    /// once both players have actually been started; a loop keeps it true
    /// across the restart.
    func play(from offset: CMTime) async {
        generation += 1
        let generation = generation
        guard !isSuspended else { return notStarted() }
        original.pause()
        processed.pause()
        var offset = offset.isNumeric ? max(offset, .zero) : .zero
        if let end = processed.currentItem?.duration, end.isNumeric, offset >= end { offset = .zero }
        // Exact seeks: a tolerance would let one side land a frame off.
        _ = await original.seek(to: sourceRange.start + offset, toleranceBefore: .zero, toleranceAfter: .zero)
        _ = await processed.seek(to: offset, toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == self.generation else { return }
        guard ready else { return notStarted() }
        _ = await original.preroll(atRate: 1)
        _ = await processed.preroll(atRate: 1)
        guard generation == self.generation else { return }
        guard ready, !isSuspended else { return notStarted() }
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock()) + Self.startLead
        original.setRate(1, time: .invalid, atHostTime: hostTime)
        processed.setRate(1, time: .invalid, atHostTime: hostTime)
        isPlaying = true
    }

    /// A start that could not happen (an item is not ready): stay paused.
    private func notStarted() {
        isPlaying = false
        original.pause()
        processed.pause()
    }

    private var ready: Bool {
        original.currentItem?.status == .readyToPlay && processed.currentItem?.status == .readyToPlay
    }

    private func loopAround() {
        guard isPlaying, !isSuspended else { return }
        loops += 1
        Task { await play(from: .zero) }
    }

    /// (original time − window start) − processed time, both read off their
    /// timebases at the same host instant, in seconds; `nil` before playback.
    func drift() -> Double? {
        guard let a = original.currentItem?.timebase, let b = processed.currentItem?.timebase else { return nil }
        let host = CMClockGetHostTimeClock()
        let now = CMClockGetTime(host)
        let ta = CMSyncConvertTime(now, from: host, to: a)
        let tb = CMSyncConvertTime(now, from: host, to: b)
        guard ta.isNumeric, tb.isNumeric else { return nil }
        return (ta - sourceRange.start - tb).seconds
    }
}
