import CoreGraphics
import CoreMedia
import CoreVideo
import Testing
@testable import UpscaleCore

@Suite struct FormattingTests {
    @Test func planLineSpanish() {
        let plan = OutputPlan(width: 2560, height: 1440, frameDuration: CMTime(value: 1001, timescale: 60000),
                              bitrate: 0, estimatedBytes: 2_100_000_000)
        #expect(DisplayFormat.planLine(plan) == "→ 2560×1440 · 59,94 fps · ~2,1 GB")

        let film = OutputPlan(width: 3840, height: 2160, frameDuration: CMTime(value: 1001, timescale: 24000),
                              bitrate: 0, estimatedBytes: 512_000_000)
        #expect(DisplayFormat.planLine(film) == "→ 3840×2160 · 23,976 fps · ~512 MB")

        // A portrait phone clip (90° transform) shows its on-screen size.
        let rotated = OutputPlan(width: 3840, height: 2160, frameDuration: CMTime(value: 1, timescale: 60),
                                 bitrate: 0, estimatedBytes: 1_000_000_000)
        #expect(DisplayFormat.planLine(rotated, transform: CGAffineTransform(rotationAngle: .pi / 2))
                == "→ 2160×3840 · 60 fps · ~1 GB")
    }

    @Test func progressLineSpanish() {
        let p = ExportProgress(fraction: 0.4199, framesPerSecond: 3.84, remaining: .seconds(25 * 60 + 30))
        #expect(DisplayFormat.progressLine(p) == "41 % · 3,8 fps · quedan 26 min")
        let start = ExportProgress(fraction: 0, framesPerSecond: 0, remaining: nil)
        #expect(DisplayFormat.progressLine(start) == "0 % · 0,0 fps · calculando…")
        #expect(DisplayFormat.remaining(.seconds(40)) == "quedan 40 s")
        #expect(DisplayFormat.remaining(.milliseconds(300)) == "quedan 1 s")
        #expect(DisplayFormat.remaining(.seconds(3900)) == "quedan 1 h 05 min")
    }

    @Test func inputLineAndClocks() {
        let info = InputInfo(url: URL(fileURLWithPath: "/tmp/anime_ep01.mp4"), width: 1280, height: 720,
                             fps: 23.976025, frameDuration: CMTime(value: 1001, timescale: 24000),
                             duration: CMTime(seconds: 23 * 60 + 41, preferredTimescale: 600),
                             audioTrackCount: 1, isHDR: false, isInterlaced: false, transform: .identity)
        #expect(DisplayFormat.inputLine(info) == "1280×720 · 23,976 fps · 23:41 · audio ✓")
        #expect(DisplayFormat.clock(3723) == "1:02:03")
        #expect(DisplayFormat.timecode(252.7) == "00:04:12")
    }

    @Test func cgImageRoundTripKeepsPixels() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let w = 5, h = 3
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            bytes[4 * i] = UInt8(i * 10)         // B
            bytes[4 * i + 1] = UInt8(200 - i)    // G
            bytes[4 * i + 2] = UInt8(i * 7)      // R
        }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try #require(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8,
                                         bytesPerRow: w * 4, space: space, bitmapInfo: info))
        let image = try #require(ctx.makeImage())

        let buffer = try PixelBuffers.bgra8(from: image, colorSpace: space)
        #expect(CVPixelBufferGetWidth(buffer) == w && CVPixelBufferGetHeight(buffer) == h)
        let back = try PixelBuffers.cgImage(from: buffer, colorSpace: space)
        let data = try #require(back.dataProvider?.data as Data?)
        for y in 0..<h {
            for x in 0..<(w * 4) {
                #expect(data[y * back.bytesPerRow + x] == bytes[y * w * 4 + x])
            }
        }
    }
}
