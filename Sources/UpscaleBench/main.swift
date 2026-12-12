import AVFoundation
import CoreML
import CoreVideo
import Foundation
import UpscaleCore

// upscale-bench: measures real export throughput, or writes a synthetic clip.

struct Usage: Error, CustomStringConvertible {
    let description: String
}

let usageText = """
usage: upscale-bench <video> [--model anime|anime-soft|general-low|general-medium|general-high]
                     [--scale 2|4|off] [--frames off|double|60|120] [--units all|ane|gpu|cpu]
                     [--out <path>] [--max-seconds N]
       upscale-bench --make-clip <path> [--width 1280 --height 720 --seconds 30 --fps 24] [--on-twos]
"""

// MARK: - Arguments

var positional: [String] = []
var options: [String: String] = [:]
var flags: Set<String> = []
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        if a == "--on-twos" { flags.insert(a) }
        else if a.hasPrefix("--") {
            guard let v = it.next() else { throw Usage(description: "missing value for \(a)") }
            options[a] = v
        } else { positional.append(a) }
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n\(usageText)\n".utf8))
    exit(2)
}

@MainActor func intOption(_ name: String, _ fallback: Int) throws -> Int {
    guard let v = options[name] else { return fallback }
    guard let n = Int(v), n > 0 else { throw Usage(description: "bad value for \(name): \(v)") }
    return n
}

// MARK: - Synthetic clip

/// H.264 clip with moving shapes, a drifting gradient, text-like stripes and
/// per-pixel noise, so it is not trivially compressible. With `onTwos` each
/// drawing is held for two frames.
func makeClip(at url: URL, width: Int, height: Int, fps: Int, seconds: Int, onTwos: Bool) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * fps / 4],
    ])
    video.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(video)
    guard writer.startWriting() else { throw writer.error ?? Usage(description: "startWriting") }
    writer.startSession(atSourceTime: .zero)

    let count = fps * seconds
    var n = 0
    while n < count {
        guard video.isReadyForMoreMediaData else { try await Task.sleep(for: .milliseconds(1)); continue }
        guard let pool = adaptor.pixelBufferPool else { throw Usage(description: "no pool") }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let buffer = pb else { throw Usage(description: "pixel buffer") }
        draw(buffer, width: width, height: height, drawing: onTwos ? n / 2 : n)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(n), timescale: Int32(fps))) else {
            throw writer.error ?? Usage(description: "append")
        }
        n += 1
    }
    video.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Usage(description: "finish") }
}

func draw(_ buffer: CVPixelBuffer, width: Int, height: Int, drawing t: Int) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
    let cx = Double(width) / 2 + Double(width) / 3 * sin(Double(t) * 0.05)
    let cy = Double(height) / 2 + Double(height) / 4 * cos(Double(t) * 0.07)
    let radius = Double(height) / 6
    let boxX = (t * 5) % max(1, width - 160), boxY = height / 8
    var seed = UInt32(truncatingIfNeeded: t &* 2_654_435_761)
    for y in 0..<height {
        let row = (base + y * rowBytes).assumingMemoryBound(to: UInt32.self)
        for x in 0..<width {
            // Drifting diagonal gradient.
            var r = (x + t * 2) * 255 / width % 256
            var g = (y + t) * 255 / height % 256
            var b = 140 + (x + y) / 16 % 80
            // Moving disc.
            let dx = Double(x) - cx, dy = Double(y) - cy
            if dx * dx + dy * dy < radius * radius { r = 240; g = 200; b = 40 }
            // Text-like stripes: 1-2 px bars inside a moving box.
            if x >= boxX, x < boxX + 160, y >= boxY, y < boxY + 90 {
                let bars = ((x - boxX) / 2 + (y - boxY) / 6) % 3 == 0
                (r, g, b) = bars ? (10, 10, 10) : (245, 245, 245)
            }
            // Fine sensor-like noise.
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Int(seed >> 28) - 8
            r = min(255, max(0, r + noise)); g = min(255, max(0, g + noise)); b = min(255, max(0, b + noise))
            row[x] = 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
        }
    }
}

// MARK: - Benchmark

func parseUnits(_ s: String) throws -> MLComputeUnits {
    switch s {
    case "all": .all
    case "ane": .cpuAndNeuralEngine
    case "gpu": .cpuAndGPU
    case "cpu": .cpuOnly
    default: throw Usage(description: "bad --units \(s)")
    }
}

func parseModel(_ s: String) throws -> UpscaleModel {
    switch s {
    case "anime": .anime
    case "anime-soft": .animeSoft
    case "general-low": .generalLow
    case "general-medium": .generalMedium
    case "general-high": .generalHigh
    default: throw Usage(description: "bad --model \(s)")
    }
}

func hms(_ s: Double) -> String {
    let t = Int(s.rounded())
    return String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}

final class Latest: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ExportProgress?
    private var capped = false
    func set(_ p: ExportProgress) { lock.withLock { value = p } }
    func get() -> ExportProgress? { lock.withLock { value } }
    func markCapped() { lock.withLock { capped = true } }
    var isCapped: Bool { lock.withLock { capped } }
}

@MainActor func bench() async throws {
    guard let path = positional.first else { throw Usage(description: "missing <video>") }
    let model = try parseModel(options["--model"] ?? "anime")
    let scale: ScaleOption = switch options["--scale"] ?? "2" {
    case "2": .x2
    case "4": .x4
    case "off": .off
    default: throw Usage(description: "bad --scale")
    }
    let frames: FrameRateTarget = switch options["--frames"] ?? "off" {
    case "off": .original
    case "double": .double
    case "60": .fps60
    case "120": .fps120
    default: throw Usage(description: "bad --frames")
    }
    let units = try parseUnits(options["--units"] ?? "all")
    let maxSeconds = options["--max-seconds"].flatMap(Double.init)

    let url = URL(filePath: path)
    let info = try await InputInspector.inspect(url)
    let settings = ExportSettings(model: model, scale: scale, frameRate: frames, dedupe: true,
                                  codec: .hevc, quality: .medium)
    let plan = try settings.plan(for: info)
    let outURL = URL(filePath: options["--out"] ?? NSTemporaryDirectory() + "upscale-bench-out.mp4")
    try? FileManager.default.removeItem(at: outURL)

    let outFps = plan.frameDuration.seconds > 0 ? 1 / plan.frameDuration.seconds : info.fps
    let srcFrames = info.duration.seconds * info.fps
    let outFrames = info.duration.seconds * outFps
    print("input:  \(info.width)x\(info.height) @ \(String(format: "%.3f", info.fps)) fps, "
          + "\(String(format: "%.1f", info.duration.seconds)) s (~\(Int(srcFrames)) frames)")
    print("plan:   model=\(model.rawValue) scale=\(scale.rawValue)x frames=\(options["--frames"] ?? "off") "
          + "units=\(options["--units"] ?? "all") -> \(plan.width)x\(plan.height) @ \(String(format: "%.3f", outFps)) fps "
          + "(~\(Int(outFrames)) output frames)")

    let upscaler: any FrameUpscaler = scale == .off
        ? PassthroughUpscaler()
        : try CoreMLUpscaler(model: model, outputScale: scale.rawValue, computeUnits: units)
    let pipeline = VideoPipeline(input: info, settings: settings, destination: outURL, upscaler: upscaler)
    let latest = Latest()
    let start = ContinuousClock.now
    let task = Task {
        try await pipeline.run { p in
            latest.set(p)
            print(String(format: "  progress %5.1f%%  %6.2f fps  remaining %@", p.fraction * 100, p.framesPerSecond,
                         p.remaining.map { hms(Double($0.components.seconds)) } ?? "-"))
        }
    }
    if let maxSeconds {
        let watchdog = Task {
            try await Task.sleep(for: .seconds(maxSeconds))
            latest.markCapped()
            task.cancel()
        }
        defer { watchdog.cancel() }
        do { _ = try await task.value } catch is CancellationError where latest.isCapped {}
    } else {
        _ = try await task.value
    }
    let capped = latest.isCapped
    let wall = (ContinuousClock.now - start) / .seconds(1)

    // When capped, extrapolate from the fraction processed.
    let fraction = capped ? (latest.get()?.fraction ?? 0) : 1
    guard fraction > 0 else { throw Usage(description: "no progress before --max-seconds") }
    let outDone = outFrames * fraction, srcDone = srcFrames * fraction
    let fpsOut = outDone / wall, fpsSrc = srcDone / wall
    print("")
    print(String(format: "wall time:        %.1f s%@", wall, capped ? " (capped, \(Int(fraction * 100))% processed)" : ""))
    print(String(format: "output fps:       %.2f", fpsOut))
    print(String(format: "source frames/s:  %.2f", fpsSrc))
    let episode = 24 * 60 * info.fps / fpsSrc
    print(String(format: "projected 24 min episode at this source fps: %@", hms(episode)))
    print(capped ? "output:           (cancelled, none written)" : "output:           \(outURL.path(percentEncoded: false))")
}

@MainActor func main() async {
    do {
        if let clip = options["--make-clip"] {
            let w = try intOption("--width", 1280), h = try intOption("--height", 720)
            let s = try intOption("--seconds", 30), f = try intOption("--fps", 24)
            try await makeClip(at: URL(filePath: clip), width: w, height: h, fps: f, seconds: s,
                               onTwos: flags.contains("--on-twos"))
            print("wrote \(clip) (\(w)x\(h) @ \(f) fps, \(s) s\(flags.contains("--on-twos") ? ", on twos" : ""))")
        } else {
            try await bench()
        }
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n\(usageText)\n".utf8))
        exit(1)
    }
}
await main()
