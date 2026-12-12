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

    /// `width` stretched by `par` (unchanged when `nil`).
    static func displayWidth(_ width: Int, _ par: PixelAspectRatio?) -> Int {
        guard let par, par.vertical > 0 else { return width }
        return Int((Double(width) * Double(par.horizontal) / Double(par.vertical)).rounded())
    }

    /// The ratio display width / coded width as a reduced rational (the best
    /// continued-fraction approximation with a denominator up to 1000);
    /// `nil` when the widths match (square pixels).
    static func from(displayWidth: Double, codedWidth: Int) -> PixelAspectRatio? {
        guard displayWidth.isFinite, displayWidth > 0, codedWidth > 0,
              abs(displayWidth - Double(codedWidth)) >= 0.5 else { return nil }
        let x = displayWidth / Double(codedWidth)
        // Convergents p/q of x; stop when close enough or q would exceed 1000.
        var (p0, q0, p1, q1) = (0, 1, 1, 0)
        var rest = x
        for _ in 0..<20 {
            let a = Int(rest.rounded(.down))
            let (p2, q2) = (a * p1 + p0, a * q1 + q0)
            guard q2 <= 1000 else { break }
            (p0, q0, p1, q1) = (p1, q1, p2, q2)
            let frac = rest - Double(a)
            if abs(Double(p1) / Double(q1) - x) <= 1e-5 * x || frac < 1e-9 { break }
            rest = 1 / frac
        }
        guard q1 > 0, p1 > 0 else { return nil }
        let par = PixelAspectRatio(horizontal: p1, vertical: q1)
        return par.isSquare ? nil : par
    }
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
    /// The video track's media timescale (0 when unknown). Range exports snap
    /// their range to it so rebased source times stay exact.
    public let timeScale: CMTimeScale

    public var hasAudio: Bool { audioTrackCount > 0 }

    /// Width as shown by players: clean aperture (or coded) width × pixel aspect ratio.
    public var displayWidth: Int {
        PixelAspectRatio.displayWidth(cleanAperture?.width ?? width, pixelAspectRatio)
    }

    /// Height as shown by players: clean aperture (or coded) height.
    public var displayHeight: Int { cleanAperture?.height ?? height }

    public init(url: URL, width: Int, height: Int, fps: Double, frameDuration: CMTime,
                duration: CMTime, audioTrackCount: Int, isHDR: Bool, isInterlaced: Bool,
                transform: CGAffineTransform, pixelAspectRatio: PixelAspectRatio? = nil,
                cleanAperture: CleanAperture? = nil, timeScale: CMTimeScale = 0) {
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
        self.timeScale = max(timeScale, 0)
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

        let (nominal, minDuration, transform, formats, naturalSize) = try await track.load(
            .nominalFrameRate, .minFrameDuration, .preferredTransform, .formatDescriptions, .naturalSize)
        let timeScale = try await track.load(.naturalTimeScale)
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
                         transform: transform,
                         pixelAspectRatio: pixelAspectRatio(format, naturalSize: naturalSize),
                         cleanAperture: cleanAperture(format), timeScale: timeScale)
    }

    /// A NaN/indefinite or empty duration would trap later in the plan.
    static func isUsableDuration(_ duration: CMTime) -> Bool {
        duration.isValid && duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0
    }

    /// The format's PixelAspectRatio extension or, when it has none, the ratio
    /// of the track's display width (`naturalSize`, before the transform) to
    /// the picture width, if the heights match (some files only carry the
    /// display size in the track header). AVFoundation's `naturalSize` is the
    /// clean aperture × PAR, so the picture is the clean aperture when there is
    /// one, otherwise the coded frame.
    static func pixelAspectRatio(_ format: CMFormatDescription, naturalSize: CGSize) -> PixelAspectRatio? {
        if hasPixelAspectRatio(format) { return pixelAspectRatio(format) }
        let coded = CMVideoFormatDescriptionGetDimensions(format)
        let aperture = cleanAperture(format)
        let picture = (width: aperture?.width ?? Int(coded.width), height: aperture?.height ?? Int(coded.height))
        guard abs(Double(naturalSize.height) - Double(picture.height)) < 0.5 else { return nil }
        return PixelAspectRatio.from(displayWidth: Double(naturalSize.width), codedWidth: picture.width)
    }

    private static func hasPixelAspectRatio(_ format: CMFormatDescription) -> Bool {
        CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) != nil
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
