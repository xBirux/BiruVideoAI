import Foundation

/// Spanish display strings the app adds to `DisplayFormat`.
enum AppFormat {
    static let locale = Locale(identifier: "es_ES")

    /// A length in seconds: "20 s", "8 s", "7,5 s".
    static func seconds(_ seconds: Double) -> String {
        let value = max(seconds, 0).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return "\(value) s"
    }
}
