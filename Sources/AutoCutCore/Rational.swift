import Foundation

/// An exact time value as used by FCPXML, e.g. "1001/30000s" or "3600s".
///
/// FCPXML stores every time as a rational number of seconds. Doing the math with
/// fractions instead of Doubles keeps cut points exactly on frame boundaries,
/// which Final Cut requires.
public struct Rational: Hashable, Comparable, CustomStringConvertible, Sendable {
    public private(set) var num: Int64
    public private(set) var den: Int64

    public init(_ num: Int64, _ den: Int64 = 1) {
        precondition(den != 0, "Rational with zero denominator")
        var n = num, d = den
        if d < 0 { n = -n; d = -d }
        let g = Rational.gcd(abs(n), d)
        self.num = g > 0 ? n / g : n
        self.den = g > 0 ? d / g : d
    }

    public static let zero = Rational(0)

    /// Parses an FCPXML time string: "0s", "3600s", "1001/30000s", "12.5s".
    public init?(fcpxml string: String?) {
        guard var s = string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix("s") { s.removeLast() }
        if let slash = s.firstIndex(of: "/") {
            guard let n = Int64(s[..<slash]), let d = Int64(s[s.index(after: slash)...]), d != 0 else { return nil }
            self.init(n, d)
        } else if let n = Int64(s) {
            self.init(n)
        } else if let v = Double(s) {
            // Decimal seconds are rare in FCPXML; store with millisecond-ish precision.
            self.init(Int64((v * 120_000).rounded()), 120_000)
        } else {
            return nil
        }
    }

    /// The value written back into FCPXML.
    public var fcpxml: String { den == 1 ? "\(num)s" : "\(num)/\(den)s" }
    public var description: String { fcpxml }
    public var seconds: Double { Double(num) / Double(den) }

    public static func + (a: Rational, b: Rational) -> Rational {
        let l = lcm(a.den, b.den)
        return Rational(a.num * (l / a.den) + b.num * (l / b.den), l)
    }
    public static func - (a: Rational, b: Rational) -> Rational { a + Rational(-b.num, b.den) }
    public static func * (a: Rational, k: Int64) -> Rational { Rational(a.num * k, a.den) }
    public static func < (a: Rational, b: Rational) -> Bool { (a - b).num < 0 }

    /// How many whole `step`s fit in this value, rounded to the nearest.
    public func roundedMultiples(of step: Rational) -> Int64 {
        // (num/den) / (sNum/sDen) = (num*sDen) / (den*sNum)
        let n = Double(num) * Double(step.den)
        let d = Double(den) * Double(step.num)
        return Int64((n / d).rounded())
    }

    /// Converts seconds to a Rational that sits exactly on the frame grid anchored at `origin`.
    public static func snapped(seconds: Double, origin: Rational, frame: Rational) -> Rational {
        let frames = Int64(((seconds - origin.seconds) / frame.seconds).rounded())
        return origin + frame * frames
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var a = a, b = b
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }
    private static func lcm(_ a: Int64, _ b: Int64) -> Int64 { a / gcd(a, b) * b }
}
