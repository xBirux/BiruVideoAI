import CoreMedia

/// A decoded source frame as seen by the scheduler.
public struct SourceFrame: Equatable, Sendable {
    /// Position of the frame in decode/presentation order.
    public let index: Int
    /// Presentation time (real PTS; VFR-safe).
    public let pts: CMTime
    public let kind: FrameKind

    public init(index: Int, pts: CMTime, kind: FrameKind) {
        self.index = index
        self.pts = pts
        self.kind = kind
    }
}

/// One frame to write. Indices are `SourceFrame.index` values of *unique*
/// source frames (the ones that went through the upscaler).
public enum OutputFrame: Equatable, Sendable {
    /// Write the (upscaled) unique source frame as is.
    case copy(sourceIndex: Int, pts: CMTime)
    /// Interpolate between two unique frames; `phase` in (0, 1).
    case interpolate(from: Int, to: Int, phase: Float, pts: CMTime)
}

/// Streaming output timing: maps source frames (with their analyzer kind) to
/// output frames at the target rate.
///
/// For interpolating targets, output times are `T_k = firstPTS + k·outDuration`
/// (exact CMTime arithmetic). The outputs in `[A.pts, B.pts)` between two
/// consecutive unique frames A and B are emitted when B is pushed:
/// - B is a cut → hold A (no interpolation across shots);
/// - B is at most `holdLimit` source frames after A → interpolate A→B;
/// - otherwise (long hold) → hold A until the source frame just before B,
///   then interpolate A→B across that last source interval only.
/// A phase of exactly 0 is emitted as a copy of A.
public struct FrameScheduler: Sendable {
    public let target: FrameRateTarget
    public let dedupe: Bool
    public let holdLimit: Int
    /// Output frame duration; `nil` keeps the source timing (`.original`, or a
    /// target that is disabled for this source rate).
    public let outputFrameDuration: CMTime?

    private var firstPTS: CMTime?
    private var nextOutput: Int64 = 0
    private var lastUnique: (index: Int, pts: CMTime)?
    private var lastSeenPTS: CMTime?

    /// Uses the given output frame duration as is (the export passes the
    /// plan's, so the scheduler and the plan can never disagree); `nil` keeps
    /// the source timing.
    public init(target: FrameRateTarget, outputFrameDuration: CMTime?, dedupe: Bool, holdLimit: Int = 3) {
        self.target = target
        self.dedupe = dedupe
        self.holdLimit = holdLimit
        self.outputFrameDuration = target == .original ? nil : outputFrameDuration
    }

    /// Derives the output rate from a source frame duration.
    public init(target: FrameRateTarget, sourceFrameDuration: CMTime, dedupe: Bool, holdLimit: Int = 3) {
        let seconds = sourceFrameDuration.seconds
        self.init(target: target, outputFrameDuration: seconds > 0 ? target.outputRate(source: 1 / seconds) : nil,
                  dedupe: dedupe, holdLimit: holdLimit)
    }

    public mutating func push(_ frame: SourceFrame) -> [OutputFrame] {
        var kind = frame.kind
        if !dedupe && kind == .duplicate { kind = .unique }
        // The first frame always counts as unique (nothing to repeat).
        if lastUnique == nil { kind = kind == .duplicate ? .unique : kind }

        guard let step = outputFrameDuration else {
            if kind != .duplicate { lastUnique = (frame.index, frame.pts) }
            return [.copy(sourceIndex: lastUnique!.index, pts: frame.pts)]
        }

        defer { lastSeenPTS = frame.pts }
        guard let a = lastUnique else {
            firstPTS = frame.pts
            lastUnique = (frame.index, frame.pts)
            return []
        }
        guard kind != .duplicate else { return [] }

        let b = (index: frame.index, pts: frame.pts)
        // Interpolation window [start, b.pts): A is held before `start`.
        let start: CMTime? = if kind == .cut {
            nil
        } else if b.index - a.index <= holdLimit {
            a.pts
        } else {
            lastSeenPTS ?? a.pts
        }
        var out: [OutputFrame] = []
        while let t = outputTime(step), t < b.pts {
            if let start, t >= start, let phase = Self.phase(t, from: start, to: b.pts), phase > 0 {
                out.append(.interpolate(from: a.index, to: b.index, phase: phase, pts: t))
            } else {
                out.append(.copy(sourceIndex: a.index, pts: t))
            }
            nextOutput += 1
        }
        lastUnique = b
        return out
    }

    /// Emits the outputs from the last unique frame up to `endPTS` (the end of
    /// the last source frame: its PTS + duration) as copies of it.
    public mutating func finish(endPTS: CMTime) -> [OutputFrame] {
        guard let step = outputFrameDuration, let a = lastUnique else { return [] }
        var out: [OutputFrame] = []
        while let t = outputTime(step), t < endPTS {
            out.append(.copy(sourceIndex: a.index, pts: t))
            nextOutput += 1
        }
        return out
    }

    private func outputTime(_ step: CMTime) -> CMTime? {
        guard let firstPTS else { return nil }
        return CMTimeAdd(firstPTS, CMTime(value: step.value * nextOutput, timescale: step.timescale))
    }

    /// (t − start) / (end − start) from exact rationals, clamped below 1.
    static func phase(_ t: CMTime, from start: CMTime, to end: CMTime) -> Float? {
        let num = CMTimeSubtract(t, start), den = CMTimeSubtract(end, start)
        guard num.isNumeric, den.isNumeric, den.value > 0 else { return nil }
        let p = (Double(num.value) * Double(den.timescale)) / (Double(den.value) * Double(num.timescale))
        return min(Float(p), Float(1).nextDown)
    }
}
