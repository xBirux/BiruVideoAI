import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

public enum InputError: Error, Equatable, Sendable, LocalizedError {
    case unreadable, noVideo

    public var errorDescription: String? {
        switch self {
        case .unreadable: "Este formato no lo puede leer macOS. Conviértelo a MP4 sin pérdida (remux) y vuelve a intentarlo."
        case .noVideo: "El archivo no contiene pista de vídeo."
        }
    }
}

/// Pixel aspect ratio (`horizontal:vertical` spacing) of non-square-pixel video.
public struct PixelAspectRatio: Equatable, Hashable, Sendable {
    public let horizontal: Int
    public let vertical: Int

    public init(horizontal: Int, vertical: Int) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    var isSquare: Bool { horizontal == vertical }
}

/// Clean aperture (the picture area inside the coded frame), in coded pixels;
/// offsets are from the centre of the coded frame.
public struct CleanAperture: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let horizontalOffset: Int
    public let verticalOffset: Int

    public init(width: Int, height: Int, horizontalOffset: Int = 0, verticalOffset: Int = 0) {
        self.width = width
        self.height = height
        self.horizontalOffset = horizontalOffset
        self.verticalOffset = verticalOffset
    }
}

public struct InputInfo: Equatable, Sendable {
    public let url: URL
    /// Coded (decoded) frame width: what the reader produces and the plan scales.
    public let width: Int
    /// Coded (decoded) frame height.
    public let height: Int
    /// Nominal frame rate.
    public let fps: Double
    /// 1/nominal frame rate as an exact rational (NTSC rates snap to
    /// k·1000/1001); the track's minimum frame duration when there is no
    /// nominal rate.
    public let frameDuration: CMTime
    public let duration: CMTime
    public let audioTrackCount: Int
    public let isHDR: Bool
    public let isInterlaced: Bool
    public let transform: CGAffineTransform
    /// Non-square pixels (`nil` when square or unspecified).
    public let pixelAspectRatio: PixelAspectRatio?
    /// Clean aperture of the source (`nil` when absent).
    public let cleanAperture: CleanAperture?

    public var hasAudio: Bool { audioTrackCount > 0 }

    /// Width as shown by players (coded width × pixel aspect ratio).
    public var displayWidth: Int {
        guard let par = pixelAspectRatio, par.vertical > 0 else { return width }
        return Int((Double(width) * Double(par.horizontal) / Double(par.vertical)).rounded())
    }

    public var displayHeight: Int { height }

    public init(url: URL, width: Int, height: Int, fps: Double, frameDuration: CMTime,
                duration: CMTime, audioTrackCount: Int, isHDR: Bool, isInterlaced: Bool,
                transform: CGAffineTransform, pixelAspectRatio: PixelAspectRatio? = nil,
                cleanAperture: CleanAperture? = nil) {
        self.url = url
        self.width = width
        self.height = height
        self.fps = fps
        self.frameDuration = frameDuration
        self.duration = duration
        self.audioTrackCount = audioTrackCount
        self.isHDR = isHDR
        self.isInterlaced = isInterlaced
        self.transform = transform
        self.pixelAspectRatio = pixelAspectRatio.flatMap { $0.isSquare ? nil : $0 }
        self.cleanAperture = cleanAperture
    }

    /// Non-fatal notices for the UI.
    public var warnings: [String] {
        var w: [String] = []
        if isHDR { w.append("Se procesará como SDR") }
        if isInterlaced { w.append("El vídeo es entrelazado; el resultado puede mostrar peine") }
        return w
    }
}

public enum InputInspector {
    public static func inspect(_ url: URL) async throws(InputError) -> InputInfo {
        do {
            return try await load(url)
        } catch let e as InputError {
            throw e
        } catch {
            throw .unreadable
        }
    }

    private static func load(_ url: URL) async throws -> InputInfo {
        let asset = AVURLAsset(url: url)
        let (playable, readable, duration) = try await asset.load(.isPlayable, .isReadable, .duration)
        guard playable, readable else { throw InputError.unreadable }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = videoTracks.first else { throw InputError.noVideo }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let (nominal, minDuration, transform, formats) = try await track.load(
            .nominalFrameRate, .minFrameDuration, .preferredTransform, .formatDescriptions)
        guard isUsableDuration(duration) else { throw InputError.unreadable }
        guard let format = formats.first else { throw InputError.unreadable }

        // Coded size: what the decoder delivers (`naturalSize` is the display
        // size, after the pixel aspect ratio).
        let coded = CMVideoFormatDescriptionGetDimensions(format)
        guard coded.width > 0, coded.height > 0 else { throw InputError.unreadable }

        let fps = Double(nominal)
        let frameDuration: CMTime
        if let rational = FrameRateTarget.sourceRational(fps), let d = FrameRateTarget.duration(fps: rational) {
            frameDuration = d
        } else if minDuration.isValid, minDuration.isNumeric, minDuration.seconds > 0 {
            frameDuration = minDuration
        } else {
            throw InputError.unreadable
        }

        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let isHDR = transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            || transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        let fields = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FieldCount) as? NSNumber
        let isInterlaced = fields?.intValue == 2

        return InputInfo(url: url, width: Int(coded.width), height: Int(coded.height),
                         fps: fps, frameDuration: frameDuration, duration: duration,
                         audioTrackCount: audioTracks.count, isHDR: isHDR, isInterlaced: isInterlaced,
                         transform: transform, pixelAspectRatio: pixelAspectRatio(format),
                         cleanAperture: cleanAperture(format))
    }

    /// A NaN/indefinite or empty duration would trap later in the plan.
    static func isUsableDuration(_ duration: CMTime) -> Bool {
        duration.isValid && duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0
    }

    static func pixelAspectRatio(_ format: CMFormatDescription) -> PixelAspectRatio? {
        guard let dict = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any],
              let h = number(dict[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String]),
              let v = number(dict[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String]),
              h > 0, v > 0
        else { return nil }
        let par = PixelAspectRatio(horizontal: Int(h.rounded()), vertical: Int(v.rounded()))
        return par.isSquare ? nil : par
    }

    static func cleanAperture(_ format: CMFormatDescription) -> CleanAperture? {
        guard let dict = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_CleanAperture) as? [String: Any],
              let w = number(dict[kCMFormatDescriptionKey_CleanApertureWidth as String]),
              let h = number(dict[kCMFormatDescriptionKey_CleanApertureHeight as String]),
              w > 0, h > 0
        else { return nil }
        let x = number(dict[kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String]) ?? 0
        let y = number(dict[kCMFormatDescriptionKey_CleanApertureVerticalOffset as String]) ?? 0
        return CleanAperture(width: Int(w.rounded()), height: Int(h.rounded()),
                             horizontalOffset: Int(x.rounded()), verticalOffset: Int(y.rounded()))
    }

    /// A format-description number: an `NSNumber`, or a `[numerator, denominator]` rational.
    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let pair = value as? [NSNumber], pair.count == 2, pair[1].doubleValue != 0 {
            return pair[0].doubleValue / pair[1].doubleValue
        }
        return nil
    }
}
