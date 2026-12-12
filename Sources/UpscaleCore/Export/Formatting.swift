import CoreGraphics
import Foundation

/// Spanish display strings for the UI (comma decimals, es_ES byte counts),
/// independent of the user's system locale.
public enum DisplayFormat {
    static let locale = Locale(identifier: "es_ES")

    /// "→ 2560×1440 · 59,94 fps · ~2,1 GB". `transform` is the source's
    /// `preferredTransform`, so rotated video shows its on-screen size; the
    /// size is the display size (clean aperture and non-square pixels applied).
    public static func planLine(_ plan: OutputPlan, transform: CGAffineTransform = .identity) -> String {
        let fps = plan.frameDuration.seconds > 0 ? 1 / plan.frameDuration.seconds : 0
        let size = plan.estimatedBytes.formatted(.byteCount(style: .file).locale(locale))
        return "→ \(dimensions(plan.displayWidth, plan.displayHeight, transform: transform)) · \(self.fps(fps)) fps · ~\(size)"
    }

    /// "41 % · 3,8 fps · quedan 26 min".
    public static func progressLine(_ progress: ExportProgress) -> String {
        let percent = Int((min(max(progress.fraction, 0), 1) * 100).rounded(.down))
        let speed = progress.framesPerSecond.formatted(.number.precision(.fractionLength(1)).locale(locale))
        return "\(percent) % · \(speed) fps · \(remaining(progress.remaining))"
    }

    /// "1280×720 · 23,976 fps · 23:41 · audio ✓" (the file name is shown
    /// separately). The size is the display size (clean aperture and non-square
    /// pixels applied).
    public static func inputLine(_ info: InputInfo) -> String {
        let audio = switch info.audioTrackCount {
        case 0: "sin audio"
        case 1: "audio ✓"
        default: "audio ✓ (\(info.audioTrackCount) pistas)"
        }
        let parts = [
            dimensions(info.displayWidth, info.displayHeight, transform: info.transform),
            "\(fps(info.fps)) fps",
            clock(info.duration.seconds),
            audio,
        ]
        return parts.joined(separator: " · ")
    }

    /// Frame rate with up to 3 decimals: "59,94", "23,976", "60".
    public static func fps(_ fps: Double) -> String {
        fps.formatted(.number.precision(.fractionLength(0...3)).locale(locale))
    }

    /// "W×H", swapped when `transform` rotates by ±90°.
    public static func dimensions(_ width: Int, _ height: Int, transform: CGAffineTransform = .identity) -> String {
        let rotated = abs(transform.b) > abs(transform.a)
        return rotated ? "\(height)×\(width)" : "\(width)×\(height)"
    }

    /// Duration as "m:ss" or "h:mm:ss" ("23:41", "1:02:03").
    public static func clock(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Timeline position as "hh:mm:ss" ("00:04:12").
    public static func timecode(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded(.down))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// "quedan 26 min", "quedan 1 h 05 min", "quedan 40 s" (never "0 s");
    /// "calculando…" when unknown.
    public static func remaining(_ duration: Duration?) -> String {
        guard let duration else { return "calculando…" }
        let seconds = max(Int(duration.components.seconds), 0)
        if seconds < 60 { return "quedan \(max(seconds, 1)) s" }
        let minutes = Int((Double(seconds) / 60).rounded(.up))
        if minutes < 60 { return "quedan \(minutes) min" }
        return String(format: "quedan %d h %02d min", minutes / 60, minutes % 60)
    }
}
