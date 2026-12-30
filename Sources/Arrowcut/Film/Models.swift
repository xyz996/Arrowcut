import AVFoundation
import Accelerate
import CoreImage

struct Clip: Identifiable, @unchecked Sendable {
    let id: Int
    let url: URL
    let duration: Double
    let fps: Double
    let size: CGSize  // upright size
    let transform: CGAffineTransform
    let hasAudio: Bool
    let isHDR: Bool
    var tag = Tag(path: "", size: 0, duration: 0)
    var thumb: CGImage?
    var thumbScore: Float = 0
    var thumbTime = 0.0
    var made: Date?  // when it was filmed, if the file says so
}

enum Template: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Whether its shots are long enough to slow down by themselves. A vlog could, but shows things as they were.
    var slows: Bool { self == .epic || self == .slow || self == .natural }
    case epic, fast, slow, natural, vlog
    var id: String { rawValue }
    var name: String {
        switch self {
        case .epic: "Epic trailer"
        case .fast: "Fast reel"
        case .slow: "Slow cinematic"
        case .natural: "Natural sound"
        case .vlog: "Vlog"
        }
    }
    var blurb: String {
        switch self {
        case .epic: "Quiet start, a big drop, a hero ending"
        case .fast: "Quick cuts on every strong beat"
        case .slow: "Long shots with room to breathe"
        case .natural: "No music, only the sound you recorded"
        case .vlog: "Your day in order, your own sound in front"
        }
    }
    /// Shot length wanted at a point (0...1) through the film.
    func pace(_ p: Double) -> Double {
        switch self {
        case .epic: p < 0.22 ? 3.0 : p < 0.45 ? 2.4 : p < 0.85 ? 1.9 : 3.2
        case .fast: p < 0.1 ? 1.8 : p < 0.88 ? 1.15 : 2.2
        case .slow: p < 0.85 ? 4.0 : 4.8
        case .natural: 3.4
        case .vlog: 8
        }
    }
    /// Longer films breathe more: 4 minutes of trailer cuts would be tiring.
    static func calm(_ length: Double) -> Double { length <= 60 ? 1 : pow(length / 60, 0.33) }
    var track: Track? { tracks.first }
    /// The music, and what follows it when the film is longer.
    var tracks: [Track] {
        switch self {
        case .epic: [.fiveArmies, .titans, .heroicAge]
        case .fast: [.titans, .fiveArmies, .heroicAge]
        case .slow, .vlog: [.heroicAge, .fiveArmies, .titans]
        case .natural: []
        }
    }
}

enum Track: String, Sendable, CaseIterable {
    case fiveArmies = "Five_Armies"
    case titans = "Strength_of_the_Titans"
    case heroicAge = "Heroic_Age"
    var title: String { rawValue.replacingOccurrences(of: "_", with: " ") }
    /// In the app, or beside the source when it runs straight from there, as the tests do.
    var url: URL? {
        if let u = Bundle.main.url(forResource: rawValue, withExtension: "mp3") { return u }
        let u = URL(fileURLWithPath: "Resources/\(rawValue).mp3")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
}

struct Settings: Sendable, Equatable, Codable {
    var landscape = true
    var vertical = true
    var namedCopies = true
    var coloredClips = false
    var youtube = true
    var template = Template.epic
    var look = Look.desert
    var strength = 0.85
    var length = 45.0  // seconds, or `all`
    var customMusic: URL?
    var naturalSound = true
    var music = true  // a vlog can do without
    var fourK = false
    var release = true  // the best shots slow down as the arrow leaves the bow
    var review = true  // look at the shots before making the video
    var name = ""
    var topic = ""
    var title = ""  // over the opening, if there is one
    var ending = false  // logo, name and a line over the last seconds
    var line = "", logo: URL?
    var usesMusic: Bool { (customMusic != nil || template.track != nil) && (template != .vlog || music) }
    var makesFilm: Bool { landscape || vertical }
    /// As long as the good footage lasts.
    static let all = 36000.0
    static let shortest = 5.0, longest = 18000.0
    /// Whether the same storyboard does for these; the look and the files to make don't matter.
    func alike(_ o: Settings) -> Bool {
        o.template == template && o.length == length && o.usesMusic == usesMusic
            && (o.release == release || !template.slows)
    }
    /// Reads a length as people write it: "4" and "4 min" are minutes, "4:30", "1:05:00", "90 s", "1 h 20 min".
    static func length(_ text: String) -> Double? {
        let digits = text.map { c -> String in
            c.isNumber ? c.wholeNumberValue.map(String.init) ?? String(c) : c == "٫" || c == "," ? "." : String(c)
        }.joined().lowercased()
        var t = 0.0
        let all = digits.trimmingCharacters(in: .whitespaces)
        if all.contains(":") {
            let p = all.split(separator: ":", omittingEmptySubsequences: false).map {
                Double($0.trimmingCharacters(in: .whitespaces))
            }
            guard (2...3).contains(p.count), p.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
            t = p.reduce(0) { $0 * 60 + $1! }
        } else {
            var rest = Substring(all)
            var found = false
            while let m = rest.prefixMatch(of: #/\s*(\d+(?:\.\d+)?)\s*([^\d\s]*)/#) {
                guard let n = Double(m.1) else { return nil }
                let u = m.2
                rest = rest[m.range.upperBound...]
                found = true
                if u.isEmpty || u.hasPrefix("m") || u.hasPrefix("د") {
                    t += n * 60
                } else if u.hasPrefix("h") || u.hasPrefix("س") {
                    t += n * 3600
                } else if u.hasPrefix("s") || u.hasPrefix("ث") {
                    t += n
                } else {
                    return nil
                }
            }
            guard found, rest.allSatisfy(\.isWhitespace) else { return nil }
        }
        return t > 0 && t.isFinite ? clamp(t.rounded(), shortest, longest) : nil
    }
}
extension Settings {
    /// Settings a later version doesn't know, or an earlier one didn't have, must not make a saved storyboard unreadable.
    init(from d: any Decoder) throws {
        self.init()
        let c = try d.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ v: inout T) {
            if let x = try? c.decodeIfPresent(T.self, forKey: k) { v = x }
        }
        // These decide what the storyboard is, so they have to be there.
        template = try c.decode(Template.self, forKey: .template)
        length = try c.decode(Double.self, forKey: .length)
        customMusic = try c.decodeIfPresent(URL.self, forKey: .customMusic)
        get(.landscape, &landscape)
        get(.vertical, &vertical)
        get(.namedCopies, &namedCopies)
        get(.coloredClips, &coloredClips)
        get(.youtube, &youtube)
        get(.look, &look)
        get(.strength, &strength)
        get(.naturalSound, &naturalSound)
        get(.music, &music)
        get(.fourK, &fourK)
        get(.release, &release)
        get(.review, &review)
        get(.name, &name)
        get(.topic, &topic)
        get(.title, &title)
        get(.ending, &ending)
        get(.line, &line)
        logo = (try? c.decodeIfPresent(URL.self, forKey: .logo)) ?? nil
    }
}

struct FrameInfo: Sendable, Codable {
    var t: Double
    var labels: [String: Float]
    var beauty: Float
    var person: CGRect?  // normalised, origin bottom-left
    var focus: CGPoint
    var sharp: Float
    var motion: Float
    var luma: Float
    var shade: Float = 0  // how bright the darker third of the picture is
    var sky: Float
    var down = false  // camera pointing at the ground
    var body: Body? = nil
    var near = false  // something close reaches into the view
    var action: Float = 0  // how much this looks like aiming
    var bad = false  // never worth showing
    var print: [Float] = []  // what it looks like; saved apart from the rest, see `Footage`
    var score: Float = 0
    enum CodingKeys: CodingKey {
        case t, labels, beauty, person, focus, sharp, motion, luma, shade, sky, down, body, near, action, bad, score
    }
}

struct ClipInfo: Sendable {
    var clip: Clip
    var frames: [FrameInfo]
    var gamma: Double
    var labels: [(String, Float)]
    var name = ""
    var moments: [Moment] = []
    var riding = false  // filmed from the saddle, a bike or a car
    var talk: [Part]?  // when somebody speaks, once it was listened to
    func window(_ a: Double, _ b: Double) -> ArraySlice<FrameInfo> {
        let lo = min(first(a - 0.08), frames.count - 1)
        let hi = first(b + 0.08) - 1
        return frames[lo...max(lo, hi)]
    }
    /// Index of the first frame at or after a time.
    private func first(_ t: Double) -> Int {
        var lo = 0
        var hi = frames.count
        while lo < hi {
            let m = (lo + hi) / 2
            if frames[m].t < t { lo = m + 1 } else { hi = m }
        }
        return lo
    }
}

struct Shot: Sendable, Paced {
    var clip: Int  // index into [ClipInfo]
    var start: Double  // source seconds
    var speed: Double
    var hit: Double? = nil  // the moment it slows down for; `speed` is the average then
    var from: Double  // film seconds
    var to: Double
    var c0: CGPoint
    var c1: CGPoint
    var push: Double
    var blackLead = 0.0  // black held before the shot
    var length: Double { to - from }
    /// Whether it goes straight on where the one before stops, so that nobody notices the cut.
    func follows(_ o: Shot) -> Bool {
        clip == o.clip && speed == o.speed && hit == nil && o.hit == nil && o.blackLead == 0
            && abs(o.start + o.length * o.speed - start) < 0.004
    }
}

/// How fast a shot runs: slow motion, as it was filmed, or a time-lapse.
enum Pace {
    static let slow = [0.25, 0.5], fast: [Double] = [2, 4, 8, 16, 32]
    static func sign(_ v: Double) -> String {
        v == 0.25 ? "¼×" : v == 0.5 ? "½×" : v == v.rounded() ? "\(Int(v))×" : String(format: "%.2f×", v)
    }
    static func name(_ v: Double) -> String { v == 1 ? "Normal" : sign(v) + (v < 1 ? " slow" : " fast") }
    static let bent = "Slow-mo"
    static func words(_ v: Double, _ hit: Double? = nil) -> String {
        if let hit { return ", slow motion at \(timecode(hit))" }
        return v == 1
            ? "" : v < 1 ? ", slow motion \(sign(v))" : v < 4 ? ", \(sign(v)) as fast" : ", time-lapse \(sign(v))"
    }
}

struct AppError: LocalizedError {
    let text: String
    init(_ t: String) { text = t }
    var errorDescription: String? { text }
}
func clamp<T: Comparable>(_ v: T, _ a: T, _ b: T) -> T { min(max(v, a), b) }
func dist(_ a: [Float], _ b: [Float]) -> Float {
    if a.count == b.count, a.count > 8 { return vDSP.distanceSquared(a, b).squareRoot() }
    var s: Float = 0
    for i in 0..<min(a.count, b.count) {
        let d = a[i] - b[i]
        s += d * d
    }
    return s.squareRoot()
}
func timecode(_ s: Double) -> String {
    let n = Int(s)
    return n < 3600
        ? String(format: "%d:%02d", n / 60, n % 60) : String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
}
/// A file size for people: "3.6 GB".
func bytes(_ n: Double) -> String {
    n >= 995e6 ? String(format: n < 9.95e9 ? "%.1f GB" : "%.0f GB", n / 1e9) : "\(max(1, Int(n / 1e6))) MB"
}
