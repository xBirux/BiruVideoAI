// The 1280×640 picture GitHub shows when the repository link is shared:
// brand gradient, icon, name and tagline on the left, a window capture on the right.
//
// Usage: swift scripts/readme_social.swift <icon.png> <capture.png> <out.png>
import AppKit

let args = CommandLine.arguments
guard args.count == 4,
      let icon = NSImage(contentsOfFile: args[1]),
      let capture = NSImage(contentsOfFile: args[2]) else {
    FileHandle.standardError.write(Data("uso: readme_social <icono.png> <captura.png> <salida.png>\n".utf8))
    exit(1)
}

let size = NSSize(width: 1280, height: 640)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Brand gradient (the icon's own fill).
let top = NSColor(displayP3Red: 0.4235, green: 0.3059, blue: 0.902, alpha: 1)
let bottom = NSColor(displayP3Red: 0.2275, green: 0.1333, blue: 0.647, alpha: 1)
NSGradient(starting: top, ending: bottom)!.draw(in: NSRect(origin: .zero, size: size), angle: -60)

// Window capture, bleeding off the right edge, with a soft shadow.
let shotWidth = 760.0
let shotHeight = shotWidth * capture.size.height / capture.size.width
let shotRect = NSRect(x: size.width - shotWidth + 120, y: (size.height - shotHeight) / 2,
                      width: shotWidth, height: shotHeight)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
shadow.shadowBlurRadius = 40
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
let clip = NSBezierPath(roundedRect: shotRect, xRadius: 18, yRadius: 18)
NSColor.black.setFill()
clip.fill()
NSGraphicsContext.restoreGraphicsState()
NSGraphicsContext.saveGraphicsState()
clip.addClip()
capture.draw(in: shotRect)
NSGraphicsContext.restoreGraphicsState()

// Icon, name and tagline.
let left = 72.0
icon.draw(in: NSRect(x: left - 10, y: 360, width: 170, height: 170))
let title = NSAttributedString(string: "BiruVideoAI", attributes: [
    .font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.white,
])
title.draw(at: NSPoint(x: left, y: 262))
let paragraph = NSMutableParagraphStyle()
paragraph.lineSpacing = 4
let tagline = NSAttributedString(string: "Reescala anime y vídeo con IA,\nen tu Mac y sin internet.", attributes: [
    .font: NSFont.systemFont(ofSize: 28, weight: .medium),
    .foregroundColor: NSColor(white: 1, alpha: 0.88), .paragraphStyle: paragraph,
])
tagline.draw(in: NSRect(x: left, y: 150, width: 420, height: 100))
let foot = NSAttributedString(string: "macOS 26 · Apple Silicon", attributes: [
    .font: NSFont.systemFont(ofSize: 20, weight: .regular), .foregroundColor: NSColor(white: 1, alpha: 0.65),
])
foot.draw(at: NSPoint(x: left, y: 92))

NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: args[3]))
print("\(args[3]) 1280×640")
