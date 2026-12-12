import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import UpscaleCore

@Suite struct PixelBufferConversionTests {
    @Test func rghaToBGRACrops() throws {
        let src = PixelBuffers.make(width: 5, height: 3, format: kCVPixelFormatType_64RGBAHalf)
        PixelBuffers.withLocked(src, readOnly: false) { b in
            for y in 0..<3 {
                let row = (b.data + y * b.rowBytes).assumingMemoryBound(to: Float16.self)
                for x in 0..<5 {
                    row[x * 4] = 1; row[x * 4 + 1] = 0.5; row[x * 4 + 2] = 0; row[x * 4 + 3] = 1
                }
            }
        }
        let dst = try PixelBuffers.tryToBGRA8(src, cropWidth: 4, cropHeight: 2)
        #expect(CVPixelBufferGetWidth(dst) == 4 && CVPixelBufferGetHeight(dst) == 2)
        #expect(CVPixelBufferGetPixelFormatType(dst) == kCVPixelFormatType_32BGRA)
        PixelBuffers.withLocked(dst, readOnly: true) { b in
            let p = b.data.assumingMemoryBound(to: UInt8.self)
            #expect(p[0] == 0 && abs(Int(p[1]) - 128) <= 1 && p[2] == 255 && p[3] == 255)
        }
    }

    @Test func cropLargerThanSourceThrows() {
        let src = PixelBuffers.make(width: 4, height: 4, format: kCVPixelFormatType_64RGBAHalf)
        #expect(throws: (any Error).self) { try PixelBuffers.tryToBGRA8(src, cropWidth: 6, cropHeight: 4) }
    }
}
