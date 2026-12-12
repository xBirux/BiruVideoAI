import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

/// The decoder's range handling, fed synthetic samples: real readers already
/// stamp the frame on screen at the range start with the start time, but may
/// also deliver frames before it (sample boundaries, decode order).
@Suite struct RangeDecoderTests {
    static let window = CMTimeRange(start: CMTime(value: 20, timescale: 1), end: CMTime(value: 40, timescale: 1))
    static let frame = CMTime(value: 1, timescale: 24)

    /// One BGRA sample per time (ticks of 1/240 s), 1/24 s long.
    private static func samples(_ ticks: [Int64]) throws -> [CMSampleBuffer] {
        try ticks.map { tick in
            let pixels = try PixelBuffers.tryMake(width: 64, height: 36, format: kCVPixelFormatType_32BGRA)
            let format = try CMVideoFormatDescription(imageBuffer: pixels)
            let timing = CMSampleTimingInfo(duration: frame, presentationTimeStamp: CMTime(value: tick, timescale: 240),
                                            decodeTimeStamp: .invalid)
            return try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
        }
    }

    /// Decodes `ticks` (1/240 s) through a decoder with `window`: the PTS
    /// and duration of each frame, and which input sample it is.
    private static func decode(_ ticks: [Int64], window: CMTimeRange? = Self.window) throws
        -> [(pts: CMTime, duration: CMTime, input: Int)] {
        let input = try samples(ticks)
        var queue = input
        let decoder = Decoder(samples: { queue.isEmpty ? nil : queue.removeFirst() }, dedupe: false,
                              fallbackDuration: frame, codedSize: (64, 36), window: window)
        var result: [(pts: CMTime, duration: CMTime, input: Int)] = []
        while let out = try decoder.next() {
            let pixels = try #require(out.pixels)
            let index = try #require(input.firstIndex { CMSampleBufferGetImageBuffer($0) === pixels })
            #expect(out.source.index == result.count)
            result.append((out.source.pts, out.duration, index))
        }
        return result
    }

    private static func t(_ ticks: Int64) -> CMTime { CMTime(value: ticks, timescale: 240) }

    @Test func frameBeforeStartIsShownAtZero() throws {
        // 19.9 s and 19.983 s precede the start: the later one is on screen at 20 s.
        let out = try Self.decode([4776, 4796, 4810, 4820])
        #expect(out.map(\.input) == [1, 2, 3])
        #expect(out.map(\.pts) == [.zero, Self.t(10), Self.t(20)])
        // It keeps its end time (19.983 s + 1/24 s → 0.025 s).
        #expect(out[0].duration == Self.t(6))
    }

    @Test func frameExactlyAtStartWins() throws {
        let out = try Self.decode([4795, 4800, 4810])
        #expect(out.map(\.input) == [1, 2])
        #expect(out.map(\.pts) == [.zero, Self.t(10)])
    }

    @Test func firstFrameAfterStartIsMovedToZero() throws {
        // The reader delivered nothing for 20 s…20.5 s: the first frame is held from 0.
        let out = try Self.decode([4920, 4930])
        #expect(out.map(\.pts) == [.zero, Self.t(130)])
        #expect(out[0].duration == Self.t(130))  // until its own end, 0.5 s + 1/24 s
    }

    @Test func onlyFramesBeforeStartStillGiveOne() throws {
        // A single long still that began before the range.
        let out = try Self.decode([4560])
        #expect(out.map(\.input) == [0])
        #expect(out.map(\.pts) == [.zero])
    }

    @Test func framesAtOrAfterTheEndAreSkipped() throws {
        let out = try Self.decode([4800, 9590, 9600, 9610])
        #expect(out.map(\.input) == [0, 1])
        #expect(out.map(\.pts) == [.zero, Self.t(4790)])
    }

    @Test func noWindowKeepsSourceTimes() throws {
        let out = try Self.decode([-10, 0, 10], window: nil)
        #expect(out.map(\.pts) == [Self.t(-10), .zero, Self.t(10)])
    }
}
