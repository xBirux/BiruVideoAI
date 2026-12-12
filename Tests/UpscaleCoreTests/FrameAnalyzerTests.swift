import CoreVideo
import Testing
@testable import UpscaleCore

@Suite struct FrameAnalyzerTests {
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

    /// Smooth gradient base image, gray-ish, as BGRA.
    static func frame(width: Int = 1280, height: Int = 720,
                      pixel: (Int, Int) -> UInt8) -> CVPixelBuffer {
        let pb = PixelBuffers.make(width: width, height: height, format: kCVPixelFormatType_32BGRA)
        PixelBuffers.withLocked(pb, readOnly: false) { b in
            let base = b.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = base + y * b.rowBytes
                for x in 0..<width {
                    let v = pixel(x, y)
                    row[x * 4] = v; row[x * 4 + 1] = v; row[x * 4 + 2] = v; row[x * 4 + 3] = 255
                }
            }
        }
        return pb
    }

    static func gradient(_ x: Int, _ y: Int) -> UInt8 { UInt8(40 + (x + y) % 100) }

    @Test func firstFrameIsUnique() {
        var a = FrameAnalyzer()
        #expect(a.classify(Self.frame(pixel: Self.gradient)) == .unique)
    }

    @Test func identicalFrameIsDuplicate() {
        var a = FrameAnalyzer()
        _ = a.classify(Self.frame(pixel: Self.gradient))
        #expect(a.classify(Self.frame(pixel: Self.gradient)) == .duplicate)
    }

    @Test func lightNoiseIsDuplicate() {
        var a = FrameAnalyzer()
        _ = a.classify(Self.frame(pixel: Self.gradient))
        var rng = RNG(state: 1)
        let noisy = Self.frame { x, y in
            let d = Int(rng.next() % 3) - 1
            return UInt8(Int(Self.gradient(x, y)) + d)
        }
        #expect(a.classify(noisy) == .duplicate)
    }

    @Test func smallLocalChangeIsUnique() {
        // A ~10×6 px mouth flap at 720p.
        var a = FrameAnalyzer()
        _ = a.classify(Self.frame(pixel: Self.gradient))
        let patched = Self.frame { x, y in
            (615..<625).contains(x) && (297..<303).contains(y)
                ? UInt8(Int(Self.gradient(x, y)) + 80) : Self.gradient(x, y)
        }
        #expect(a.classify(patched) == .unique)
    }

    @Test func slowFadeAccumulatesIntoUniqueFrames() {
        // +1.5 luma per frame: below the repeat threshold frame to frame, but
        // the change against the last unique frame keeps growing.
        var a = FrameAnalyzer()
        var kinds: [FrameKind] = []
        for i in 0..<30 {
            let offset = Int((1.5 * Double(i)).rounded())
            kinds.append(a.classify(Self.frame { x, y in UInt8(Int(Self.gradient(x, y)) + offset) }))
        }
        #expect(!kinds.contains(.cut))
        #expect(kinds.filter { $0 == .unique }.count >= 10)
        // Never more than two duplicates in a row (≥ 3.0 accumulated after 2 frames).
        var run = 0
        for kind in kinds {
            run = kind == .duplicate ? run + 1 : 0
            #expect(run <= 2)
        }
    }

    @Test func duplicateDoesNotMoveTheRepeatReference() {
        var a = FrameAnalyzer()
        _ = a.classify(Self.frame(pixel: Self.gradient))
        #expect(a.classify(Self.frame { x, y in Self.gradient(x, y) + 2 }) == .duplicate)
        // +4 against the last unique frame (+2 against the previous one).
        #expect(a.classify(Self.frame { x, y in Self.gradient(x, y) + 4 }) == .unique)
    }

    @Test func moderateGlobalChangeIsCut() {
        // Between the old (35) and current (25) cut thresholds.
        var a = FrameAnalyzer()
        #expect(a.cutThreshold == 25 && a.repeatThreshold == 3)
        _ = a.classify(Self.frame(pixel: Self.gradient))
        #expect(a.classify(Self.frame { x, y in Self.gradient(x, y) + 30 }) == .cut)
    }

    @Test func differentShotIsCut() {
        // Unrelated random images. Per-pixel noise would average out in the
        // thumbnail, so use random 64 px tiles (a "scene" of blobs).
        func scene(seed: UInt64) -> CVPixelBuffer {
            var rng = RNG(state: seed)
            var tiles = [UInt8](); for _ in 0..<(20 * 12) { tiles.append(UInt8(rng.next() % 256)) }
            return Self.frame { x, y in tiles[(y / 64) * 20 + x / 64] }
        }
        var a = FrameAnalyzer()
        _ = a.classify(scene(seed: 7))
        #expect(a.classify(scene(seed: 99)) == .cut)
    }

    @Test func sizeChangeIsCut() {
        var a = FrameAnalyzer()
        _ = a.classify(Self.frame(pixel: Self.gradient))
        #expect(a.classify(Self.frame(width: 640, height: 360, pixel: Self.gradient)) == .cut)
    }

    @Test func oddSizesWork() {
        var a = FrameAnalyzer()
        let f = Self.frame(width: 853, height: 481, pixel: Self.gradient)
        _ = a.classify(f)
        #expect(a.classify(f) == .duplicate)
    }
}
