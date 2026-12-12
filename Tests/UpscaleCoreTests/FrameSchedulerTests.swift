import CoreMedia
import Testing
@testable import UpscaleCore

@Suite struct FrameSchedulerTests {
    /// Deterministic generator (SplitMix64) so tests are reproducible.
    struct RNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    static func t(_ value: Int64, _ timescale: Int32) -> CMTime {
        CMTime(value: value, timescale: timescale)
    }

    /// Frames at a constant rate: frame i at i·frameDuration, kinds from `kind`.
    static func frames(_ count: Int, duration: CMTime,
                       kind: (Int) -> FrameKind = { _ in .unique }) -> [SourceFrame] {
        (0..<count).map { i in
            SourceFrame(index: i,
                        pts: t(duration.value * Int64(i), duration.timescale),
                        kind: kind(i))
        }
    }

    static func run(_ s: inout FrameScheduler, _ frames: [SourceFrame], endPTS: CMTime?) -> [OutputFrame] {
        var out: [OutputFrame] = []
        for f in frames { out += s.push(f) }
        if let endPTS { out += s.finish(endPTS: endPTS) }
        return out
    }

    /// Image identity of an output (ignores its PTS).
    static func content(_ o: OutputFrame) -> String {
        switch o {
        case .copy(let i, _): "copy(\(i))"
        case .interpolate(let a, let b, let p, _): "interp(\(a),\(b),\(p))"
        }
    }

    static func pts(_ o: OutputFrame) -> CMTime {
        switch o {
        case .copy(_, let p), .interpolate(_, _, _, let p): p
        }
    }

    // MARK: - Target rates

    @Test func outputRateMapping() {
        #expect(FrameRateTarget.original.outputRate(source: 24) == nil)
        #expect(FrameRateTarget.double.outputRate(source: 24) == Self.t(1, 48))
        #expect(FrameRateTarget.double.outputRate(source: 24000.0 / 1001) == Self.t(1001, 48000))
        #expect(FrameRateTarget.double.outputRate(source: 23.976) == Self.t(1001, 48000))
        #expect(FrameRateTarget.double.outputRate(source: 29.97) == Self.t(1001, 60000))
        #expect(FrameRateTarget.fps60.outputRate(source: 23.976) == Self.t(1001, 60000))
        #expect(FrameRateTarget.fps60.outputRate(source: 29.97) == Self.t(1001, 60000))
        #expect(FrameRateTarget.fps60.outputRate(source: 25) == Self.t(1, 60))
        #expect(FrameRateTarget.fps60.outputRate(source: 24) == Self.t(1, 60))
        #expect(FrameRateTarget.fps120.outputRate(source: 59.94) == Self.t(1001, 120000))
        #expect(FrameRateTarget.fps120.outputRate(source: 30) == Self.t(1, 120))
        // Disabled when the target is not faster than the source.
        #expect(FrameRateTarget.fps60.outputRate(source: 59.94) == nil)
        #expect(FrameRateTarget.fps60.outputRate(source: 60) == nil)
        #expect(FrameRateTarget.fps60.outputRate(source: 90) == nil)
        #expect(FrameRateTarget.fps120.outputRate(source: 120) == nil)
    }

    // MARK: - Scheduling

    @Test func originalRateCopiesEveryFrame() {
        var s = FrameScheduler(target: .original, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let src = Self.frames(24, duration: Self.t(1, 24)) { $0 % 2 == 1 ? .duplicate : .unique }
        let out = Self.run(&s, src, endPTS: Self.t(24, 24))
        let expected = (0..<24).map { i in
            OutputFrame.copy(sourceIndex: i - i % 2, pts: Self.t(Int64(i), 24))
        }
        #expect(out == expected)
    }

    @Test func doubleRate24() {
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let out = Self.run(&s, Self.frames(24, duration: Self.t(1, 24)), endPTS: Self.t(24, 24))
        #expect(out.count == 48)
        let expected: [OutputFrame] = (0..<48).map { j in
            let pts = Self.t(Int64(j), 48)
            if j % 2 == 0 || j == 47 {   // the last one has no later frame: held by finish
                return .copy(sourceIndex: j / 2, pts: pts)
            }
            return .interpolate(from: j / 2, to: j / 2 + 1, phase: 0.5, pts: pts)
        }
        #expect(out == expected)
    }

    @Test func explicitOutputFrameDurationIsUsedAsIs() {
        let step = Self.t(50, 2987)  // 2 × 29.87 fps
        var s = FrameScheduler(target: .double, outputFrameDuration: step, dedupe: true)
        #expect(s.outputFrameDuration == step)
        let out = Self.run(&s, Self.frames(10, duration: Self.t(100, 2987)), endPTS: Self.t(1000, 2987))
        #expect(out.count == 20)
        for (i, o) in out.enumerated() { #expect(Self.pts(o) == Self.t(50 * Int64(i), 2987)) }
        // `.original` always keeps the source timing.
        #expect(FrameScheduler(target: .original, outputFrameDuration: step, dedupe: true).outputFrameDuration == nil)
    }

    @Test func fps60From23976() {
        let src = Self.t(1001, 24000)
        #expect(FrameRateTarget.fps60.outputRate(source: 24000.0 / 1001) == Self.t(1001, 60000))
        var s = FrameScheduler(target: .fps60, sourceFrameDuration: src, dedupe: true)
        let frames = Self.frames(240, duration: src)                 // 10.01 s
        let out = Self.run(&s, frames, endPTS: Self.t(1001 * 240, 24000))
        let step = Self.t(1001, 60000)
        for (k, o) in out.enumerated() {
            #expect(Self.pts(o) == Self.t(1001 * Int64(k), 60000))
            if case .interpolate(_, _, let p, _) = o { #expect(p > 0 && p < 1) }
        }
        for k in 1..<out.count {
            #expect(CMTimeSubtract(Self.pts(out[k]), Self.pts(out[k - 1])) == step)
        }
        let inTenSeconds = out.filter { Self.pts($0) < Self.t(10, 1) }.count
        #expect(abs(inTenSeconds - 599) <= 1)
    }

    @Test func animeOnTwosInterpolatesBetweenDrawings() {
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let src = Self.frames(24, duration: Self.t(1, 24)) { $0 % 2 == 1 ? .duplicate : .unique }
        var streamed: [OutputFrame] = []
        for f in src { streamed += s.push(f) }
        // Every interval between drawings is resolved while streaming: 11 intervals × 4 outputs.
        #expect(streamed.count == 44)
        for k in 1..<streamed.count {
            #expect(Self.content(streamed[k]) != Self.content(streamed[k - 1]))
        }
        for o in streamed {
            switch o {
            case .copy(let i, _):
                #expect(i % 2 == 0)
            case .interpolate(let a, let b, let p, _):
                #expect(b - a == 2 && a % 2 == 0)
                #expect([Float(0.25), 0.5, 0.75].contains(p))
            }
        }
        #expect(Array(streamed.prefix(4)) == [
            .copy(sourceIndex: 0, pts: Self.t(0, 48)),
            .interpolate(from: 0, to: 2, phase: 0.25, pts: Self.t(1, 48)),
            .interpolate(from: 0, to: 2, phase: 0.5, pts: Self.t(2, 48)),
            .interpolate(from: 0, to: 2, phase: 0.75, pts: Self.t(3, 48)),
        ])
        // The tail after the last drawing has nothing to interpolate towards: it is held.
        let tail = s.finish(endPTS: Self.t(24, 24))
        #expect(tail == (44..<48).map { .copy(sourceIndex: 22, pts: Self.t(Int64($0), 48)) })
    }

    @Test func longHoldInterpolatesOnlyLastInterval() {
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let src = Self.frames(11, duration: Self.t(1, 24)) { $0 == 0 || $0 == 10 ? .unique : .duplicate }
        var out: [OutputFrame] = []
        for f in src.prefix(10) { out += s.push(f) }
        #expect(out.isEmpty)              // nothing resolved until the closing unique frame
        out += s.push(src[10])
        var expected = (0..<19).map { OutputFrame.copy(sourceIndex: 0, pts: Self.t(Int64($0), 48)) }
        expected.append(.interpolate(from: 0, to: 10, phase: 0.5, pts: Self.t(19, 48)))
        #expect(out == expected)
    }

    @Test func cutIsNeverInterpolated() {
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let src = Self.frames(10, duration: Self.t(1, 24)) { $0 == 5 ? .cut : .unique }
        let out = Self.run(&s, src, endPTS: Self.t(10, 24))
        #expect(out.count == 20)
        #expect(out[7] == .interpolate(from: 3, to: 4, phase: 0.5, pts: Self.t(7, 48)))
        #expect(out[8] == .copy(sourceIndex: 4, pts: Self.t(8, 48)))
        #expect(out[9] == .copy(sourceIndex: 4, pts: Self.t(9, 48)))
        #expect(out[10] == .copy(sourceIndex: 5, pts: Self.t(10, 48)))
        #expect(out[11] == .interpolate(from: 5, to: 6, phase: 0.5, pts: Self.t(11, 48)))
        for o in out {
            if case .interpolate(let a, let b, _, _) = o { #expect(!(a == 4 && b == 5)) }
        }
    }

    @Test func dedupeOffTreatsDuplicatesAsUnique() {
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: false)
        let src = Self.frames(4, duration: Self.t(1, 24)) { $0 == 1 ? .duplicate : ($0 == 3 ? .cut : .unique) }
        let out = Self.run(&s, src, endPTS: Self.t(4, 24))
        #expect(out == [
            .copy(sourceIndex: 0, pts: Self.t(0, 48)),
            .interpolate(from: 0, to: 1, phase: 0.5, pts: Self.t(1, 48)),
            .copy(sourceIndex: 1, pts: Self.t(2, 48)),
            .interpolate(from: 1, to: 2, phase: 0.5, pts: Self.t(3, 48)),
            .copy(sourceIndex: 2, pts: Self.t(4, 48)),
            .copy(sourceIndex: 2, pts: Self.t(5, 48)),     // cut still honoured
            .copy(sourceIndex: 3, pts: Self.t(6, 48)),
            .copy(sourceIndex: 3, pts: Self.t(7, 48)),
        ])
    }

    @Test func variableFrameRateUsesPTS() {
        // Nominal 24 fps on a 24000 timescale (1000 ticks/frame), each PTS jittered by up to ±20 %.
        var rng = RNG(state: 42)
        let first: Int64 = 5_000
        let ptsValues: [Int64] = (0..<48).map { i in
            let jitter = Int64(rng.next() % 401) - 200
            return first + 1000 * Int64(i) + (i == 0 ? 0 : jitter)
        }
        let src = ptsValues.enumerated().map {
            SourceFrame(index: $0.offset, pts: Self.t($0.element, 24000), kind: .unique)
        }
        let srcPTS = src.map(\.pts)
        var s = FrameScheduler(target: .double, sourceFrameDuration: Self.t(1, 24), dedupe: true)
        let end = Self.t(ptsValues.last! + 1000, 24000)
        let out = Self.run(&s, src, endPTS: end)

        let step = Self.t(1, 48)
        #expect(!out.isEmpty)
        for (k, o) in out.enumerated() {
            let pts = Self.pts(o)
            #expect(pts == CMTimeAdd(srcPTS[0], Self.t(Int64(k), 48)))
            if k > 0 { #expect(CMTimeSubtract(pts, Self.pts(out[k - 1])) == step) }
            #expect(pts < end)
            switch o {
            case .copy(let i, _):
                #expect(srcPTS[i] <= pts)
                if i + 1 < srcPTS.count { #expect(pts < srcPTS[i + 1]) }
            case .interpolate(let a, let b, let p, _):
                #expect(b == a + 1)
                #expect(srcPTS[a] < pts && pts < srcPTS[b])
                let expected = (pts.seconds - srcPTS[a].seconds) / (srcPTS[b].seconds - srcPTS[a].seconds)
                #expect(abs(Double(p) - expected) < 1e-5)
            }
        }
        // Covers [first PTS, end) at the output step.
        let ticks = ptsValues.last! + 1000 - first           // 24000 ticks/s, 500 ticks/output
        #expect(out.count == Int((ticks + 499) / 500))
    }
}
