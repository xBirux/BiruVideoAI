// Before/after picture for the README: the same frame of the source, enlarged
// normally (Lanczos), and of the AI-upscaled clip, cropped to one region and
// set side by side with labels.
//
// Usage: swift scripts/readme_compare.swift <source.mp4> <upscaled.mp4> <t_source> <t_upscaled>
//                                           <x,y,w,h> <label> <out.png>
// `x,y,w,h` is the crop in source pixels (top-left origin). The upscaled frame
// is searched within ±3 frames of `t_upscaled` for the one that best matches
// the source frame, so the two halves always show the same moment; the match
// error of the chosen frame and of its neighbours is printed.
import AVFoundation
import AppKit
import CoreImage

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("readme_compare: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 8 else {
    fail("uso: <fuente.mp4> <reescalado.mp4> <t_fuente> <t_reescalado> <x,y,w,h> <etiqueta> <salida.png>")
}
guard let tSource = Double(args[3]), let tUpscaled = Double(args[4]) else { fail("tiempos no válidos") }
let crop = args[5].split(separator: ",").compactMap { Double($0) }
guard crop.count == 4 else { fail("recorte no válido: \(args[5])") }
let afterLabel = args[6]
let output = URL(filePath: args[7])

func frame(_ path: String, at seconds: Double) async throws -> CGImage {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(filePath: path)))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    generator.appliesPreferredTrackTransform = true
    return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
}

let ci = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

/// `image` resized to `size` with Lanczos.
func lanczos(_ image: CGImage, to size: CGSize) -> CIImage {
    let input = CIImage(cgImage: image)
    let filter = CIFilter(name: "CILanczosScaleTransform")!
    filter.setValue(input, forKey: kCIInputImageKey)
    filter.setValue(size.height / input.extent.height, forKey: kCIInputScaleKey)
    filter.setValue((size.width / input.extent.width) / (size.height / input.extent.height),
                    forKey: kCIInputAspectRatioKey)
    return filter.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
}

/// Mean absolute difference (0…255) of the two images at a small common size.
func difference(_ a: CGImage, _ b: CGImage) -> Double {
    let size = CGSize(width: 214, height: 120)
    func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
        ci.render(lanczos(image, to: size), toBitmap: &data, rowBytes: Int(size.width) * 4,
                  bounds: CGRect(origin: .zero, size: size), format: .RGBA8,
                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return data
    }
    let (pa, pb) = (pixels(a), pixels(b))
    var sum = 0
    for i in pa.indices where i % 4 != 3 { sum += abs(Int(pa[i]) - Int(pb[i])) }
    return Double(sum) / Double(pa.count / 4 * 3)
}

let source = try await frame(args[1], at: tSource)
guard crop[0] >= 0, crop[1] >= 0, crop[2] > 0, crop[3] > 0,
      crop[0] + crop[2] <= Double(source.width), crop[1] + crop[3] <= Double(source.height) else {
    fail("el recorte \(crop.map { Int($0) }) se sale del fotograma de \(source.width)×\(source.height)")
}
let fps = try await AVURLAsset(url: URL(filePath: args[2])).loadTracks(withMediaType: .video).first?
    .load(.nominalFrameRate) ?? 24
var candidates: [(offset: Int, image: CGImage, error: Double)] = []
for offset in -3...3 {
    let t = tUpscaled + Double(offset) / Double(fps)
    guard t >= 0, let image = try? await frame(args[2], at: t) else { continue }
    candidates.append((offset, image, difference(source, image)))
}
guard let best = candidates.min(by: { $0.error < $1.error }) else { fail("no se pudo leer el vídeo reescalado") }
for candidate in candidates {
    print(String(format: "desfase %+d fotogramas: diferencia %.2f%@", candidate.offset, candidate.error,
                 candidate.offset == best.offset ? "  ← elegido" : ""))
}
// Same frame → small difference (≈ 1 on 0–255 here); a neighbour in motion is
// clearly larger. Nothing small means the times do not line up.
guard best.error <= 6 else {
    fail(String(format: "ningún fotograma coincide (diferencia mínima %.2f); revisa los tiempos", best.error))
}
if let second = candidates.filter({ $0.offset != best.offset }).map(\.error).min(), second < best.error * 1.25 {
    print("aviso: la escena apenas se mueve; el fotograma elegido no se distingue bien de sus vecinos")
}

let scale = Double(best.image.width) / Double(source.width)
let sourceSize = CGSize(width: source.width, height: source.height)
let after = CIImage(cgImage: best.image)
let before = lanczos(source, to: CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale))

// The crop in output pixels, with Core Image's bottom-left origin.
let cw = crop[2] * scale, ch = crop[3] * scale
let region = CGRect(x: crop[0] * scale, y: Double(best.image.height) - (crop[1] + crop[3]) * scale,
                    width: cw, height: ch)
func cropped(_ image: CIImage) -> CGImage {
    ci.createCGImage(image.cropped(to: region), from: region, format: .RGBA8,
                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
}

let gap = 6.0
let width = Int(cw * 2 + gap), height = Int(ch)
guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("contexto") }
context.setFillColor(CGColor(gray: 1, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
context.draw(cropped(before), in: CGRect(x: 0, y: 0, width: cw, height: ch))
context.draw(cropped(after), in: CGRect(x: cw + gap, y: 0, width: cw, height: ch))

NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
func pill(_ text: String, x: Double) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white,
    ]
    let label = NSAttributedString(string: text, attributes: attributes)
    let size = label.size()
    let box = CGRect(x: x + 16, y: ch - size.height - 30, width: size.width + 28, height: size.height + 14)
    NSColor(white: 0, alpha: 0.62).setFill()
    NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
    label.draw(at: CGPoint(x: box.minX + 14, y: box.minY + 7))
}
pill("Ampliado normal", x: 0)
pill(afterLabel, x: cw + gap)

let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: output)
print("\(output.path) \(width)×\(height)")
