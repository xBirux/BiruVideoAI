// Renders the icon macOS shows for an app bundle (from its Assets.car) to PNGs.
// Usage: swift scripts/render_app_icon.swift <App.app> <out-dir> [sizes...]
import AppKit

let args = CommandLine.arguments
guard args.count >= 3 else { FileHandle.standardError.write("usage: render_app_icon <app> <outdir> [sizes]\n".data(using: .utf8)!); exit(64) }
let app = args[1], out = URL(filePath: args[2], directoryHint: .isDirectory)
let sizes = args.count > 3 ? args[3...].compactMap { Int($0) } : [16, 32, 128, 512, 1024]
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
// Prefer the bundle's own compiled icon (Assets.car); NSWorkspace may hand back a
// loading placeholder for bundles LaunchServices has not indexed yet.
let icon = Bundle(path: app)?.image(forResource: "AppIcon") ?? NSWorkspace.shared.icon(forFile: app)
for px in sizes {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    icon.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: "icon_\(px).png"))
}
print(out.path)
