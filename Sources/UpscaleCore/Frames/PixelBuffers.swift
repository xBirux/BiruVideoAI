import Accelerate
import CoreVideo
import Foundation

/// IOSurface-backed pixel buffer helpers.
public enum PixelBuffers {
    /// Attributes shared by every buffer the engine creates (IOSurface is
    /// required by VTFrameProcessor).
    static func attributes(width: Int, height: Int, format: OSType) -> [String: Any] {
        [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
    }

    /// A new IOSurface-backed pixel buffer. Traps on invalid arguments or
    /// allocation failure; production paths use `tryMake`.
    public static func make(width: Int, height: Int, format: OSType) -> CVPixelBuffer {
        do {
            return try tryMake(width: width, height: height, format: format)
        } catch {
            preconditionFailure("CVPixelBufferCreate \(width)x\(height) failed: \(error)")
        }
    }

    /// A new IOSurface-backed pixel buffer; throws `UpscalerError.pixelBuffer` on failure.
    static func tryMake(width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format,
                                         attributes(width: width, height: height, format: format) as CFDictionary,
                                         &pb)
        guard status == kCVReturnSuccess, let pb else { throw UpscalerError.pixelBuffer(status) }
        return pb
    }

    /// Converts an RGhA (`64RGBAHalf`) buffer to 8-bit BGRA (values clamped to
    /// [0, 1]). A BGRA input is returned as is. Traps on allocation failure;
    /// production paths use `tryToBGRA8`.
    public static func toBGRA8(_ src: CVPixelBuffer) -> CVPixelBuffer {
        do {
            return try tryToBGRA8(src)
        } catch {
            preconditionFailure("toBGRA8 failed: \(error)")
        }
    }

    /// Converts an RGhA (`64RGBAHalf`) or BGRA buffer to a new 8-bit BGRA buffer,
    /// keeping the top-left `cropWidth`×`cropHeight` pixels (default: all). A BGRA
    /// input that needs no crop is returned as is. Throws on an unsupported
    /// format, a crop larger than the source, or allocation failure.
    public static func tryToBGRA8(_ src: CVPixelBuffer, cropWidth: Int? = nil, cropHeight: Int? = nil) throws -> CVPixelBuffer {
        let w = cropWidth ?? CVPixelBufferGetWidth(src), h = cropHeight ?? CVPixelBufferGetHeight(src)
        let format = CVPixelBufferGetPixelFormatType(src)
        if format == kCVPixelFormatType_32BGRA, w == CVPixelBufferGetWidth(src), h == CVPixelBufferGetHeight(src) {
            return src
        }
        try checkConvertible(src, width: w, height: h)
        let dst = try tryMake(width: w, height: h, format: kCVPixelFormatType_32BGRA)
        try convertToBGRA8(src, into: dst)
        return dst
    }

    /// Converts `src` (RGhA or BGRA) into the 8-bit BGRA buffer `dst`, cropping
    /// `src` to `dst`'s size (top-left). Throws if `src` is smaller than `dst` or
    /// either format is unsupported.
    static func convertToBGRA8(_ src: CVPixelBuffer, into dst: CVPixelBuffer) throws {
        let w = CVPixelBufferGetWidth(dst), h = CVPixelBufferGetHeight(dst)
        let dstFormat = CVPixelBufferGetPixelFormatType(dst)
        guard dstFormat == kCVPixelFormatType_32BGRA else { throw UpscalerError.unsupportedPixelFormat(dstFormat) }
        try checkConvertible(src, width: w, height: h)
        let bgra = CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_32BGRA
        withLocked(src, readOnly: true) { s in
            withLocked(dst, readOnly: false) { d in
                if bgra {
                    var s = vImage_Buffer(data: s.data, height: d.height, width: d.width, rowBytes: s.rowBytes)
                    var d = d
                    check(vImageCopyBuffer(&s, &d, 4, vImage_Flags(kvImageNoFlags)))
                    return
                }
                // Half → 8-bit over all 4 interleaved channels, then RGBA → BGRA in place.
                var s4 = vImage_Buffer(data: s.data, height: d.height, width: d.width * 4, rowBytes: s.rowBytes)
                var d4 = vImage_Buffer(data: d.data, height: d.height, width: d.width * 4, rowBytes: d.rowBytes)
                check(vImageConvert_Planar16FtoPlanar8(&s4, &d4, vImage_Flags(kvImageNoFlags)))
                var dd = d
                check(vImagePermuteChannels_ARGB8888(&dd, &dd, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags)))
            }
        }
    }

    /// `src` is RGhA or BGRA and at least `width`×`height` (both positive).
    private static func checkConvertible(_ src: CVPixelBuffer, width: Int, height: Int) throws {
        let format = CVPixelBufferGetPixelFormatType(src)
        guard format == kCVPixelFormatType_64RGBAHalf || format == kCVPixelFormatType_32BGRA else {
            throw UpscalerError.unsupportedPixelFormat(format)
        }
        guard width > 0, height > 0, width <= CVPixelBufferGetWidth(src), height <= CVPixelBufferGetHeight(src) else {
            throw UpscalerError.invalidCrop(width: width, height: height,
                                            source: (CVPixelBufferGetWidth(src), CVPixelBufferGetHeight(src)))
        }
    }

    /// BGRA 8-bit → RGhA of the same size (RGB /255, alpha forced to 1).
    static func convertBGRA8ToRGhA(_ src: CVPixelBuffer, into dst: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        let rgba = UnsafeMutableRawPointer.allocate(byteCount: w * h * 4, alignment: 64)
        defer { rgba.deallocate() }
        var tmp = vImage_Buffer(data: rgba, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        withLocked(src, readOnly: true) { s in
            var s = s
            check(vImagePermuteChannelsWithMaskedInsert_ARGB8888(
                &s, &tmp, [2, 1, 0, 3], 0x1, [0, 0, 0, 255], vImage_Flags(kvImageNoFlags)))
        }
        withLocked(dst, readOnly: false) { d in
            var t4 = vImage_Buffer(data: tmp.data, height: tmp.height, width: tmp.width * 4, rowBytes: tmp.rowBytes)
            var d4 = vImage_Buffer(data: d.data, height: d.height, width: d.width * 4, rowBytes: d.rowBytes)
            check(vImageConvert_Planar8toPlanar16F(&t4, &d4, vImage_Flags(kvImageNoFlags)))
        }
    }

    /// Runs `body` with a vImage view of the (single-plane) buffer's pixels.
    static func withLocked<R>(_ pb: CVPixelBuffer, readOnly: Bool, _ body: (vImage_Buffer) throws -> R) rethrows -> R {
        let flags: CVPixelBufferLockFlags = readOnly ? .readOnly : []
        CVPixelBufferLockBaseAddress(pb, flags)
        defer { CVPixelBufferUnlockBaseAddress(pb, flags) }
        let buffer = vImage_Buffer(data: CVPixelBufferGetBaseAddress(pb),
                                   height: vImagePixelCount(CVPixelBufferGetHeight(pb)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(pb)),
                                   rowBytes: CVPixelBufferGetBytesPerRow(pb))
        return try body(buffer)
    }

    /// vImage calls here only fail on programmer error (bad geometry).
    static func check(_ error: vImage_Error, _ what: StaticString = #function) {
        precondition(error == kvImageNoError, "vImage error \(error) in \(what)")
    }
}

/// Reuses IOSurface-backed buffers of one format; recreated when the size changes.
final class PixelBufferPool {
    private let format: OSType
    private var pool: CVPixelBufferPool?
    private var size = (width: 0, height: 0)

    init(format: OSType) { self.format = format }

    func buffer(width: Int, height: Int) throws -> CVPixelBuffer {
        if pool == nil || size != (width, height) {
            var newPool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                kCFAllocatorDefault, nil,
                PixelBuffers.attributes(width: width, height: height, format: format) as CFDictionary,
                &newPool)
            guard status == kCVReturnSuccess, let newPool else { throw UpscalerError.pixelBuffer(status) }
            pool = newPool
            size = (width, height)
        }
        var pb: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool!, &pb)
        guard status == kCVReturnSuccess, let pb else { throw UpscalerError.pixelBuffer(status) }
        return pb
    }
}
