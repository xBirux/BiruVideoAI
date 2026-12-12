import CoreGraphics
import CoreVideo
import Foundation

/// CGImage ↔ pixel buffer bridges for single-frame previews.
extension PixelBuffers {
    /// Draws `image` 1:1 into a new IOSurface-backed 8-bit BGRA buffer, in
    /// `colorSpace` (pass the image's own RGB space to keep pixel values as is).
    public static func bgra8(from image: CGImage, colorSpace: CGColorSpace) throws -> CVPixelBuffer {
        let w = image.width, h = image.height
        let pb = try tryMake(width: w, height: h, format: kCVPixelFormatType_32BGRA)
        let drawn = withLocked(pb, readOnly: false) { buffer -> Bool in
            let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let ctx = CGContext(data: buffer.data, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: buffer.rowBytes, space: colorSpace, bitmapInfo: info)
            else { return false }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw UpscalerError.pixelBuffer(kCVReturnError) }
        return pb
    }

    /// Copies an RGhA or BGRA buffer into a new CGImage tagged with `colorSpace`.
    public static func cgImage(from buffer: CVPixelBuffer, colorSpace: CGColorSpace) throws -> CGImage {
        let bgra = try tryToBGRA8(buffer)
        let w = CVPixelBufferGetWidth(bgra), h = CVPixelBufferGetHeight(bgra)
        let (data, rowBytes) = withLocked(bgra, readOnly: true) { b in
            (Data(bytes: b.data, count: b.rowBytes * h), b.rowBytes)
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: info,
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent)
        else { throw UpscalerError.pixelBuffer(kCVReturnError) }
        return image
    }
}
