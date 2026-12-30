import Foundation

/// A shot that runs as filmed, drops into slow motion just before one instant, such as an arrow leaving the bow,
/// and speeds up again after it. Times are in seconds from that instant.
enum Bend {
    static let slow = 0.25
    private static let before = 0.07, into = 0.16, after = 0.2, out = 0.3, more = 1 / slow - 1

    /// How deep in slow motion it is at a moment of the footage, 0 to 1.
    private static func depth(_ x: Double) -> Double {
        let t = x < -before ? (x + before + into) / into : x > after ? (after + out - x) / out : 1
        let u = clamp(t, 0, 1)
        return u * u * (3 - 2 * u)
    }
    /// The same, added up from the instant on.
    private static func area(_ x: Double) -> Double {
        func rest(_ t: Double) -> Double {
            let u = clamp(t, 0, 1)
            return 0.5 - (u * u * u - u * u * u * u / 2)
        }
        if x >= 0 { return x <= after ? x : after + out * rest((after + out - x) / out) }
        return x >= -before ? x : -before - into * rest((x + before + into) / into)
    }
    /// How fast the footage runs at one of its moments.
    static func speed(_ x: Double) -> Double { 1 / (1 + more * depth(x)) }
    /// When a moment of the footage is on screen.
    static func film(_ x: Double) -> Double { x + more * area(x) }
    /// Which moment of the footage is on screen.
    static func source(_ f: Double) -> Double {
        var lo = min(f, 0)
        var hi = max(f, 0)
        var x = f / 2
        for _ in 0..<40 {
            let d = film(x) - f
            if abs(d) < 1e-9 { break }
            if d > 0 { hi = x } else { lo = x }
            let n = x - d * speed(x)
            x = n > lo && n < hi ? n : (lo + hi) / 2
        }
        return x
    }
}

/// A piece of footage with its own sense of time: one speed all through, or a bend around `hit`.
protocol Paced {
    var start: Double { get }
    var speed: Double { get }
    var hit: Double? { get }
}
extension Paced {
    /// Seconds of film from the beginning of the piece to a moment of the clip.
    func film(at t: Double) -> Double { hit.map { Bend.film(t - $0) - Bend.film(start - $0) } ?? (t - start) / speed }
    /// The moment of the clip that is on screen after so many seconds of film.
    func source(at f: Double) -> Double { hit.map { $0 + Bend.source(f + Bend.film(start - $0)) } ?? start + f * speed }
    /// How fast it runs just then.
    func pace(at f: Double) -> Double { hit.map { Bend.speed(source(at: f) - $0) } ?? speed }
}
