import AppKit
import AVFoundation
import SwiftUI

/// The original (left) and the processed clip (right) playing in sync and in a
/// loop, aspect-fit into the same rect and split by a draggable curtain. The
/// original plays `sourceRange` of `source`, muted; the processed clip plays
/// from 0 with its own audio. While `isSuspended` (an export runs) it stays
/// paused and does not loop; the user resumes it afterwards.
struct ComparePlayerView: View {
    let source: URL
    let sourceRange: CMTimeRange
    let processed: URL
    var isSuspended = false

    @State private var playback: ComparePlayback?
    /// Curtain position across the picture, 0…1.
    @State private var split: CGFloat = 0.5
    /// The window this view is in, and whether it is full screen.
    @State private var host = HostWindow()
    @State private var isFullScreen = false
    @FocusState private var curtainFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let rect = CompareGeometry.fitRect(aspect: playback?.videoSize, in: geo.size)
            ZStack(alignment: .topLeading) {
                Color.clear
                if rect.width > 0 {
                    // The picture's card: black behind letterboxing, with the shadow.
                    RoundedRectangle(cornerRadius: Layout.pictureRadius)
                        .fill(.black)
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 10)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
                if let playback {
                    CompareLayers(playback: playback, split: split)
                }
                if rect.width > 0 {
                    curtain(in: rect)
                    badge("Original", systemImage: "film")
                        .fixedSize()
                        .position(x: rect.minX + 62, y: rect.minY + 26)
                    badge("Con IA", systemImage: "sparkles")
                        .fixedSize()
                        .position(x: rect.maxX - 58, y: rect.minY + 26)
                }
                if let failure = playback?.failure {
                    Label(failure, systemImage: "exclamationmark.circle.fill")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: Capsule())
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard rect.width > 0 else { return }
                split = min(max((value.location.x - rect.minX) / rect.width, 0), 1)
                curtainFocused = true
            })
            // Outside the curtain's drag gesture, so clicks reach the buttons.
            .overlay {
                if rect.width > 0 {
                    controls
                        .fixedSize()
                        .position(x: rect.minX + 62, y: rect.maxY - 34)
                }
            }
        }
        .clipped()
        .task(id: processed) {
            // SwiftUI may start this after `onDisappear`: nothing to set up then.
            guard !Task.isCancelled else { return }
            playback?.stop()
            let playback = ComparePlayback(source: source, sourceRange: sourceRange, processed: processed)
            playback.isSuspended = isSuspended
            self.playback = playback
            await playback.start()
        }
        .onChange(of: isSuspended) { _, suspended in
            playback?.isSuspended = suspended
        }
        .onDisappear {
            playback?.stop()
            playback = nil
        }
        .background(WindowReader { window in
            host.window = window
            isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if let window = host.window, note.object as? NSWindow === window { isFullScreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if let window = host.window, note.object as? NSWindow === window { isFullScreen = false }
        }
    }

    private func curtain(in rect: CGRect) -> some View {
        let x = rect.minX + split * rect.width
        return ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: rect.height)
                .shadow(color: .black.opacity(0.5), radius: 2)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: 34, height: 34)
                .background(.white, in: Circle())
                .overlay(Circle().stroke(Color.accentColor, lineWidth: curtainFocused ? 3 : 0))
                .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
        }
        .position(x: x, y: rect.midY)
        .focusable()
        .focused($curtainFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(by: -0.02) }
        .onKeyPress(.rightArrow) { move(by: 0.02) }
        // Space plays/pauses only while the comparison has focus (a click on
        // it gives it focus), never stealing space from other controls.
        .onKeyPress(.space) {
            playback?.togglePlayback()
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel("Cortina de comparación")
        .accessibilityValue("\(Int((split * 100).rounded())) % original")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = move(by: 0.05)
            case .decrement: _ = move(by: -0.05)
            @unknown default: break
            }
        }
    }

    private func move(by delta: CGFloat) -> KeyPress.Result {
        split = min(max(split + delta, 0), 1)
        return .handled
    }

    /// Play/pause and full screen, floating over the bottom of the picture.
    private var controls: some View {
        let isPlaying = playback?.isPlaying ?? false
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    playback?.togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 20, height: 20)
                }
                .disabled(playback == nil || isSuspended)
                .help(isSuspended ? "En pausa mientras se exporta"
                      : isPlaying ? "Pausar (espacio)" : "Reproducir (espacio)")
                .accessibilityLabel(isPlaying ? "Pausar" : "Reproducir")

                Button {
                    host.window?.toggleFullScreen(nil)
                } label: {
                    Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left"
                                                   : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 20, height: 20)
                }
                .help(isFullScreen ? "Salir de pantalla completa" : "Pantalla completa")
                .accessibilityLabel(isFullScreen ? "Salir de pantalla completa" : "Pantalla completa")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
        }
    }

    private func badge(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: Capsule())
            .accessibilityHidden(true)
    }
}

/// Holds the hosting window weakly (set by `WindowReader`).
@MainActor
final class HostWindow {
    weak var window: NSWindow?
}

/// Reports the window its (invisible) view is placed in, and changes of it.
struct WindowReader: NSViewRepresentable {
    let onChange: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: (@MainActor (NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Not during SwiftUI's update pass: the callback sets state.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onChange?(self.window)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

enum CompareGeometry {
    /// The rect a picture of `aspect` takes when aspect-fit and centred in
    /// `size`; `.zero` when either is unknown or empty.
    static func fitRect(aspect: CGSize?, in size: CGSize) -> CGRect {
        guard let aspect, aspect.width > 0, aspect.height > 0, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(size.width / aspect.width, size.height / aspect.height)
        let w = aspect.width * scale, h = aspect.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

// MARK: - Playback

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

// MARK: - Layers

/// Hosts the two `AVPlayerLayer`s: the original below, the processed clip
/// above, masked to the right of the curtain.
private struct CompareLayers: NSViewRepresentable {
    let playback: ComparePlayback
    let split: CGFloat

    func makeNSView(context: Context) -> CompareLayersView { CompareLayersView() }

    func updateNSView(_ view: CompareLayersView, context: Context) {
        if view.originalLayer.player !== playback.original { view.originalLayer.player = playback.original }
        if view.processedLayer.player !== playback.processed { view.processedLayer.player = playback.processed }
        view.videoSize = playback.videoSize
        view.split = split
    }

    static func dismantleNSView(_ view: CompareLayersView, coordinator: ()) {
        view.originalLayer.player = nil
        view.processedLayer.player = nil
    }
}

private final class CompareLayersView: NSView {
    let originalLayer = AVPlayerLayer()
    let processedLayer = AVPlayerLayer()
    private let maskLayer = CALayer()

    var split: CGFloat = 0.5 { didSet { if split != oldValue { needsLayout = true } } }
    var videoSize: CGSize? { didSet { if videoSize != oldValue { needsLayout = true } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        for player in [originalLayer, processedLayer] {
            // Both fill the same fitted rect exactly, even if the processed
            // clip's size differs by rounding.
            player.videoGravity = .resize
            player.cornerRadius = Layout.pictureRadius
            player.cornerCurve = .continuous
            player.masksToBounds = true
            layer?.addSublayer(player)
        }
        maskLayer.backgroundColor = NSColor.black.cgColor
        processedLayer.mask = maskLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Centred, so the flipped/unflipped origin does not matter.
        let rect = CompareGeometry.fitRect(aspect: videoSize, in: bounds.size)
        originalLayer.frame = rect
        processedLayer.frame = rect
        let x = (rect.width * split).rounded()
        maskLayer.frame = CGRect(x: x, y: 0, width: max(rect.width - x, 0), height: rect.height)
        CATransaction.commit()
    }

    /// Mouse events go to the SwiftUI curtain above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
