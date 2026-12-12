import CoreMedia

/// Output frame rate chosen by the user.
public enum FrameRateTarget: Hashable, CaseIterable, Sendable {
    /// Keep the source timing (one output per source frame).
    case original
    /// Twice the source rate.
    case double
    /// 60 fps (60000/1001 for NTSC sources).
    case fps60
    /// 120 fps (120000/1001 for NTSC sources).
    case fps120

    /// Rates treated as NTSC (k·1000/1001) when the source is within ±0.01 fps.
    static let ntscBases: [Int64] = [24, 30, 60]

    /// The source rate as an exact rational `num/den` fps: NTSC rates snap to
    /// k·1000/1001, anything else is rounded to 1/1000 fps.
    static func sourceRational(_ fps: Double) -> (num: Int64, den: Int64)? {
        guard fps.isFinite, fps > 0 else { return nil }
        for k in ntscBases where abs(fps - Double(k * 1000) / 1001) <= 0.01 {
            return (k * 1000, 1001)
        }
        let num = Int64((fps * 1000).rounded())
        return num > 0 ? (num, 1000) : nil
    }

    /// Output frame duration for a source of `source` fps; `nil` for `.original`
    /// (source timing is kept) and when the target is not faster than the source
    /// (the option is disabled).
    public func outputRate(source: Double) -> CMTime? {
        guard self != .original, let src = Self.sourceRational(source) else { return nil }
        let ntsc = src.den == 1001
        let target: (num: Int64, den: Int64) = switch self {
        case .original: (0, 1)   // unreachable (guarded above)
        case .double: (2 * src.num, src.den)
        case .fps60: ntsc ? (60_000, 1001) : (60, 1)
        case .fps120: ntsc ? (120_000, 1001) : (120, 1)
        }
        // Disabled unless target > source (cross-multiplied, exact).
        guard target.num * src.den > src.num * target.den else { return nil }
        return Self.duration(fps: target)
    }

    /// 1/fps as a CMTime, reduced so the timescale stays small.
    static func duration(fps: (num: Int64, den: Int64)) -> CMTime? {
        func gcd(_ a: Int64, _ b: Int64) -> Int64 { b == 0 ? a : gcd(b, a % b) }
        let g = gcd(fps.num, fps.den)
        let value = fps.den / g, timescale = fps.num / g
        guard timescale <= Int64(Int32.max) else { return nil }
        return CMTime(value: value, timescale: Int32(timescale))
    }
}
