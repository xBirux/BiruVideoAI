import Foundation

/// Spanish display strings the app adds to `DisplayFormat`.
enum AppFormat {
    static let locale = Locale(identifier: "es_ES")

    /// A length in seconds: "20 s", "8 s", "7,5 s".
    static func seconds(_ seconds: Double) -> String {
        let value = max(seconds, 0).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(value) s"
    }

    /// The same length for VoiceOver: "20 segundos", "1 segundo", "7,5 segundos".
    static func spokenSeconds(_ seconds: Double) -> String {
        let value = max(seconds, 0)
        let text = value.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(text) \(text == "1" ? "segundo" : "segundos")"
    }

    /// "40 s" under a minute (at least 1 s); above it, minutes rounded to the
    /// nearest: "1 min" (61 s), "2 min" (90 s), "1 h 05 min".
    static func approximate(_ duration: Duration) -> String {
        let seconds = max(Int(duration.components.seconds), 1)
        if seconds < 60 { return "\(seconds) s" }
        let minutes = Int((Double(seconds) / 60).rounded(.toNearestOrAwayFromZero))
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }
}
