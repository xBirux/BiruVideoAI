import CoreGraphics
import CoreMedia
import Foundation

public enum Codec: Hashable, CaseIterable, Sendable { case hevc, h264 }
public enum Quality: Hashable, CaseIterable, Sendable { case medium, high, max }

public enum ScaleOption: Int, Hashable, CaseIterable, Sendable {
    case off = 1, x2 = 2, x4 = 4
}

public enum PlanError: Error, Equatable, Sendable, LocalizedError {
    case tooLarge, h264TooLarge, frameRateNotHigher

    public var errorDescription: String? {
        switch self {
        case .tooLarge: "La salida superaría 8K (7680×4320). Elige una escala menor."
        case .h264TooLarge: "H.264 solo admite hasta 4096×2304. Usa HEVC o una escala menor."
        case .frameRateNotHigher: "El vídeo ya tiene esa tasa de fotogramas o más."
        }
    }
}

/// What the user chose in the UI.
public struct ExportSettings: Equatable, Sendable {
    public var model: UpscaleModel
    public var scale: ScaleOption
    public var frameRate: FrameRateTarget
    public var dedupe: Bool
    public var codec: Codec
    public var quality: Quality

    public init(model: UpscaleModel, scale: ScaleOption, frameRate: FrameRateTarget,
                dedupe: Bool, codec: Codec, quality: Quality) {
        self.model = model
        self.scale = scale
        self.frameRate = frameRate
        self.dedupe = dedupe
        self.codec = codec
        self.quality = quality
    }
}

/// Resolved output parameters, shown live in the UI and used by the pipeline.
public struct OutputPlan: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Duration of one output frame.
    public let frameDuration: CMTime
    /// Video bitrate in bits per second.
    public let bitrate: Int
    public let estimatedBytes: Int64
    /// The source's pixel aspect ratio, carried to the output (`nil`: square).
    public let pixelAspectRatio: PixelAspectRatio?
    /// The source's clean aperture scaled to the output (`nil`: none).
    public let cleanAperture: CleanAperture?

    init(width: Int, height: Int, frameDuration: CMTime, bitrate: Int, estimatedBytes: Int64,
         pixelAspectRatio: PixelAspectRatio? = nil, cleanAperture: CleanAperture? = nil) {
        self.width = width
        self.height = height
        self.frameDuration = frameDuration
        self.bitrate = bitrate
        self.estimatedBytes = estimatedBytes
        self.pixelAspectRatio = pixelAspectRatio
        self.cleanAperture = cleanAperture
    }

    /// Width as shown by players: clean aperture (or coded) width × pixel aspect ratio.
    public var displayWidth: Int {
        PixelAspectRatio.displayWidth(cleanAperture?.width ?? width, pixelAspectRatio)
    }

    /// Height as shown by players: clean aperture (or coded) height.
    public var displayHeight: Int { cleanAperture?.height ?? height }
}

extension UpscaleModel {
    /// Repeat detection is meant for drawn animation (held drawings); for live
    /// action it would mostly drop subtle real motion, so it starts off there.
    public var defaultDedupe: Bool {
        switch self {
        case .anime, .animeSoft: true
        case .generalLow, .generalMedium, .generalHigh: false
        }
    }
}

extension ExportSettings {
    static let audioBitrate = 256_000

    /// Call after `model` changed from `previous`: switching between an anime
    /// model and Vídeo real resets `dedupe` to the new model's default (the user
    /// can still change it afterwards); Anime ↔ Anime (suave) and changing the
    /// denoise level keep it.
    public mutating func applyModelDefaults(previous: UpscaleModel) {
        if model.defaultDedupe != previous.defaultDedupe { dedupe = model.defaultDedupe }
    }

    /// Bits per pixel per frame for HEVC; H.264 uses 1.5×.
    var bitsPerPixel: Double {
        let hevc: Double = switch quality {
        case .medium: 0.05
        case .high: 0.08
        case .max: 0.12
        }
        return codec == .h264 ? hevc * 1.5 : hevc
    }

    /// Output size is the *coded* source size × scale; the pixel aspect ratio
    /// and clean aperture are carried so players show the same shape.
    public func plan(for input: InputInfo) throws(PlanError) -> OutputPlan {
        let s = scale.rawValue
        let width = (input.width * s) & ~1
        let height = (input.height * s) & ~1
        let big = max(width, height), small = min(width, height)
        if big > 7680 || small > 4320 { throw .tooLarge }
        if codec == .h264, big > 4096 || small > 2304 { throw .h264TooLarge }

        let frameDuration: CMTime
        if frameRate == .original {
            frameDuration = input.frameDuration
        } else if let d = frameRate.outputRate(source: input.fps) {
            frameDuration = d
        } else {
            throw .frameRateNotHigher
        }

        let fpsOut = frameDuration.seconds > 0 ? 1 / frameDuration.seconds : input.fps
        let bitrate = Int(Double(width) * Double(height) * fpsOut * bitsPerPixel)
        let seconds = max(input.duration.seconds, 0)
        let audio = Double(Self.audioBitrate * input.audioTrackCount)
        let bytes = (Double(bitrate) + audio) * seconds / 8
        let aperture = input.cleanAperture.map {
            CleanAperture(width: min($0.width * s, width), height: min($0.height * s, height),
                          horizontalOffset: $0.horizontalOffset * s, verticalOffset: $0.verticalOffset * s)
        }
        return OutputPlan(width: width, height: height, frameDuration: frameDuration,
                          bitrate: bitrate, estimatedBytes: Int64(bytes),
                          pixelAspectRatio: input.pixelAspectRatio, cleanAperture: aperture)
    }
}
