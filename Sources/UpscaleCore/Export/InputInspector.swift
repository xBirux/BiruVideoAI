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

public struct InputInfo: Equatable, Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    /// Nominal frame rate.
    public let fps: Double
    /// Minimum frame duration of the video track (or 1/nominalFrameRate).
    public let frameDuration: CMTime
    public let duration: CMTime
    public let audioTrackCount: Int
    public let isHDR: Bool
    public let isInterlaced: Bool
    public let transform: CGAffineTransform

    public var hasAudio: Bool { audioTrackCount > 0 }

    public init(url: URL, width: Int, height: Int, fps: Double, frameDuration: CMTime,
                duration: CMTime, audioTrackCount: Int, isHDR: Bool, isInterlaced: Bool,
                transform: CGAffineTransform) {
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

        let (size, nominal, minDuration, transform, formats) = try await track.load(
            .naturalSize, .nominalFrameRate, .minFrameDuration, .preferredTransform, .formatDescriptions)

        let fps = Double(nominal)
        var frameDuration = minDuration
        if !(minDuration.isValid && minDuration.isNumeric && minDuration.seconds > 0) {
            guard fps > 0 else { throw InputError.unreadable }
            frameDuration = CMTime(seconds: 1 / fps, preferredTimescale: 90_000)
        }

        var isHDR = false, isInterlaced = false
        if let fd = formats.first {
            let transfer = CMFormatDescriptionGetExtension(fd, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            isHDR = transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
                || transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            let fields = CMFormatDescriptionGetExtension(fd, extensionKey: kCMFormatDescriptionExtension_FieldCount) as? NSNumber
            isInterlaced = fields?.intValue == 2
        }

        return InputInfo(url: url, width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                         fps: fps, frameDuration: frameDuration, duration: duration,
                         audioTrackCount: audioTracks.count, isHDR: isHDR, isInterlaced: isInterlaced,
                         transform: transform)
    }
}
