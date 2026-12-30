import Accelerate
import Foundation

/// A piece of the track that plays without a break, in track seconds. Before 0 the music hasn't come in yet.
struct Part: Equatable, Sendable, Codable {
    var from: Double, to: Double
    var length: Double { to - from }
}

/// One piece of music and where its beats are. `sounds` describes what is heard around each beat, to find places that can be joined.
final class Song: Sendable {
    let url: URL?, pcm: PCM, beats: [Beat], sounds: [[Float]], usual: Float
    let loud: Float  // how loud it is on the whole

    init(_ p: PCM, _ u: URL? = nil) {
        url = u
        pcm = p
        loud = max(p.rms(0, p.seconds), 1e-4)
        let (b, bands) = Music.listen(p)
        beats = b
        // From 0.8 s before each beat to 1.6 s after it, every 40 ms.
        let n = bands.count
        let k = bands.first?.count ?? 0
        sounds = b.map { x in
            let at = Int(x.t * PCM.rate / Double(Music.hop)) - 2
            return stride(from: at - 80, to: at + 160, by: 4).flatMap { i in
                i >= 0 && i < n ? bands[i] : [Float](repeating: 0, count: k)
            }
        }
        var sum: Float = 0
        var count: Float = 0
        for i in stride(from: 0, to: sounds.count, by: 7) {
            for j in stride(from: i + 5, to: sounds.count, by: 11) {
                sum += vDSP.distanceSquared(sounds[i], sounds[j]).squareRoot()
                count += 1
            }
        }
        usual = max(sum / max(count, 1), 1e-3)
    }
}

/// The soundtrack a film is cut from, as long as it has to be: one song, or several after another. Each is kept in
/// memory once, however often it comes back.
final class Reel: Sendable {
    /// A song, or silence, in samples from the start.
    struct Spot: Sendable { let song: Int?, from: Int, to: Int }
    let songs: [Song], spots: [Spot], beats: [Beat], end: Double
    private let heard: [(song: Int, beat: Int)], usual: Float
    static let lead = 0.04  // joins go in a touch before a hit, to keep its attack

    /// The songs in this order, over and over until it is `want` seconds long, with `rest` seconds of silence between them.
    init(_ all: [Song], atLeast want: Double, rest: Double = 0) {
        songs = all
        var s: [Spot] = []
        var at = 0
        var k = 0
        repeat {
            if at > 0, rest > 0 {
                let n = Int(rest * PCM.rate)
                s.append(Spot(song: nil, from: at, to: at + n))
                at += n
            }
            let n = all[k % all.count].pcm.count
            s.append(Spot(song: k % all.count, from: at, to: at + n))
            at += n
            k += 1
        } while Double(at) / PCM.rate < want && all[(k - 1) % all.count].pcm.seconds > 1
        spots = s
        end = Double(at) / PCM.rate
        usual = all.map(\.usual).reduce(0, +) / Float(all.count)
        var b: [Beat] = []
        var h: [(Int, Int)] = []
        for x in s {
            if let i = x.song {
                for (j, y) in all[i].beats.enumerated() {
                    b.append(Beat(t: y.t + Double(x.from) / PCM.rate, s: y.s))
                    h.append((i, j))
                }
            }
        }
        beats = b
        heard = h
    }
    private func sound(_ i: Int) -> [Float] { songs[heard[i].song].sounds[heard[i].beat] }

    /// Adds a stretch of it to some sound, exactly to the sample. Places before its start or after its end stay silent.
    func play(_ from: Int, _ count: Int, into p: inout PCM, at: Int, gain: (Int) -> Float) {
        for x in spots where x.from < from + count && x.to > from {
            guard let i = x.song else { continue }
            let s = songs[i].pcm
            for n in max(from, x.from)..<min(from + count, x.to) {
                let g = gain(n - from)
                let o = at + n - from
                p.l[o] += s.l[n - x.from] * g
                p.r[o] += s.r[n - x.from] * g
            }
        }
    }
    /// The songs heard in a part, where they begin in their own file, and when.
    func pieces(_ a: Double, _ b: Double) -> [(song: Song, from: Double, at: Double, length: Double)] {
        spots.compactMap { x in
            guard let i = x.song else { return nil }
            let p = Double(x.from) / PCM.rate
            let lo = max(a, p)
            let hi = min(b, Double(x.to) / PCM.rate)
            return hi - lo > 0.001 ? (songs[i], lo - p, lo - a, hi - lo) : nil
        }
    }

    /// How unlike the music around two beats is: about 0.45 when it repeats itself there, 0.95 for two random places.
    func seam(_ h: Int, _ t: Int) -> Float { vDSP.distanceSquared(sound(h), sound(t)).squareRoot() / usual }
    /// How much a jump from one beat to another would be heard. A strong hit covers a join, even between unlike parts.
    private func cost(_ h: Int, _ t: Int) -> Float {
        0.1 + clamp((seam(h, t) - 0.42) / 0.5, 0, 1.2) - 0.3 * beats[t].s - 0.12 * beats[h].s + 0.2
    }

    /// The first beat at or after a time.
    private func first(_ t: Double) -> Int {
        var lo = 0
        var hi = beats.count
        while lo < hi {
            let m = (lo + hi) / 2
            if beats[m].t < t { lo = m + 1 } else { hi = m }
        }
        return lo
    }

    /// A longer way to a point in the first song than it can make by itself, for films of more than a minute: other songs
    /// come before it, the first of them from somewhere in the middle, and each plays to its end.
    func before(_ b: Double, _ x: Double) -> (parts: [Part], cost: Float)? {
        var need = x - b
        var out = [Part(from: 0, to: b)]
        var k = 0
        let list = (Array(spots.dropFirst()) + spots.prefix(1)).filter { $0.song != nil && $0.to > $0.from }
        guard x > 63, need > 5, !list.isEmpty else { return nil }
        while true {
            let s = list[k % list.count]
            let from = Double(s.from) / PCM.rate
            let to = Double(s.to) / PCM.rate
            k += 1
            if need > to - from {
                out.insert(Part(from: from, to: to), at: 0)
                need -= to - from
                continue
            }
            let near = beats.filter { abs($0.t - Self.lead - to + need) < 0.25 && $0.t < to }.max { $0.s < $1.s }.map {
                $0.t - Self.lead
            }
            out.insert(Part(from: near ?? to - need, to: to), at: 0)
            return (out, 0.4)
        }
    }

    /// Gets from one point of the track to another in the time given, by leaving parts out or playing them again.
    /// The way in may skip the opening of the track or come in late (`wait` is how much that hurts), and the way out may
    /// stop before its ending, if nothing better is found.
    func route(_ a: Double, _ b: Double, _ x: Double, wayIn: Bool, wait: Float = 0) -> (parts: [Part], cost: Float)? {
        struct Jump { var h: Int, t: Int, times: Int, by: Double, c: Float }
        let more = x - (b - a)
        let slack = min(0.7, 0.2 + 0.08 * x)
        if abs(more) < 0.02 { return ([Part(from: a, to: b)], 0) }
        var best: (parts: [Part], cost: Float)?
        func offer(_ c: Float, _ p: () -> [Part]) { if c < best?.cost ?? .infinity { best = (p(), c) } }
        func off(_ v: Double) -> Float { Float(abs(v)) * 0.7 }
        func at(_ i: Int) -> Double { beats[i].t - Self.lead }
        if more < 0 {
            if wayIn {
                let start = b - x + Self.lead
                let close = min(0.25, slack)
                let near = beats.filter { abs($0.t - start) < close && $0.t >= a + Self.lead }.max { $0.s < $1.s }.map {
                    $0.t - Self.lead
                }
                offer(0.15 + Float(min(0.4, -more * 0.05))) { [Part(from: near ?? b - x, to: b)] }
            } else {
                offer(1.9) { [Part(from: a, to: a + x)] }
            }
        } else if wayIn, more < 3.05 {
            offer(0.3 + wait + Float(more) * 0.2) { [Part(from: a - more, to: b)] }
        }
        let hits = beats.indices.filter { beats[$0].t > a + 0.02 && beats[$0].t < b - 0.02 }
        // On a long way there is always one good jump of the right length. A pause between songs gives way unheard.
        if hits.count > 700 {
            for x in spots where x.song == nil {
                let lo = Double(x.from) / PCM.rate
                let hi = Double(x.to) / PCM.rate
                let mid = (lo + hi) / 2
                if lo > a, hi < b, abs(more) < (hi - lo) / 2 - 1 {
                    return ([Part(from: a, to: mid), Part(from: mid - more, to: b)], 0)
                }
            }
            for h in hits where beats[h].t > a + 0.8 {
                var t = first(beats[h].t - more - slack)
                while t < beats.count, beats[t].t < beats[h].t - more + slack {
                    if t != h, beats[t].t > a + 0.02, beats[t].t < b - 0.8 {
                        let by = beats[h].t - beats[t].t
                        offer(cost(h, t) + off(by - more)) { [Part(from: a, to: at(h)), Part(from: at(t), to: b)] }
                    }
                    t += 1
                }
            }
            return best
        }
        // Every jump between two beats on the way, the least noticeable ones, and passages played up to three times more.
        var jumps: [Jump] = []
        for h in hits where beats[h].t > a + 0.8 {
            for t in hits where beats[t].t < b - 0.8 {
                let by = beats[h].t - beats[t].t
                guard abs(by) > 0.9 || abs(by - more) < slack else { continue }
                let c = cost(h, t)
                if t != h, c < 1.4 { jumps.append(Jump(h: h, t: t, times: 1, by: by, c: c)) }
            }
        }
        func way(_ list: [Jump]) -> [Part] {
            var p: [Part] = []
            var from = a
            for j in list {
                for _ in 0..<j.times {
                    p.append(Part(from: from, to: at(j.h)))
                    from = at(j.t)
                }
            }
            return p + [Part(from: from, to: b)]
        }
        for j in jumps where abs(j.by - more) < slack { offer(j.c + off(j.by - more)) { way([j]) } }
        if best?.cost ?? 9 > 0.45 {
            jumps = Array(jumps.filter { $0.c < 0.85 }.sorted { $0.c < $1.c }.prefix(900))
            for j in jumps where j.by > 1.6 {
                for n in 2...3 {
                    var k = j
                    k.times = n
                    k.by = j.by * Double(n)
                    k.c = j.c * Float(n) + 0.1 * Float(n - 1)
                    jumps.append(k)
                }
            }
            jumps.sort { $0.by < $1.by }
            for j in jumps {
                if abs(j.by - more) < slack { offer(j.c + off(j.by - more)) { way([j]) } }
                var lo = 0
                var hi = jumps.count
                while lo < hi {
                    let m = (lo + hi) / 2
                    if jumps[m].by < more - j.by - slack { lo = m + 1 } else { hi = m }
                }
                while lo < jumps.count, jumps[lo].by < more - j.by + slack {
                    let k = jumps[lo]
                    lo += 1
                    if beats[k.h].t > beats[j.t].t + 1.6 {
                        offer(0.1 + j.c + k.c + off(j.by + k.by - more)) { way([j, k]) }
                    }
                }
            }
        }
        return best
    }
}

/// The soundtrack as cut for the film: the way in, then everything from the drop on.
struct Score: Sendable {
    let reel: Reel?
    private(set) var intro: [Part] = [], body: [Part] = []
    let hit: Double?  // where the drop is in the track
    private(set) var beats: [Beat] = []  // in film seconds
    private(set) var seams: Float = 0  // how much the joins made since the first cut would be heard
    private(set) var length: Double  // of the film
    private let wait: Float  // how much a late start hurts: little if the clips can be heard meanwhile
    private let first: (intro: [Part], body: [Part], beats: [Beat])
    private let pulse: [Beat]  // in track seconds

    /// How the track was cut at first. Every later cut starts from this, so a storyboard keeps it once.
    struct Base: Codable, Equatable, Sendable {
        var end: Double, hit: Double?, wait: Float, intro: [Part], body: [Part], beats: [Beat], pulse: [Beat]
    }
    /// How it is cut at one step of the storyboard.
    struct Cut: Codable, Equatable, Sendable { var intro: [Part], body: [Part], seams: Float, length: Double }
    var base: Base? {
        reel.map {
            Base(
                end: $0.end, hit: hit, wait: wait, intro: first.intro, body: first.body, beats: first.beats,
                pulse: pulse)
        }
    }
    var cut: Cut { Cut(intro: intro, body: body, seams: seams, length: length) }
    /// The soundtrack of a saved storyboard.
    init(_ reel: Reel, _ b: Base) {
        self.reel = reel
        hit = b.hit
        wait = b.wait
        first = (b.intro, b.body, b.beats)
        pulse = b.pulse
        length = 0
    }
    /// The same track, cut like this.
    func cut(_ c: Cut) -> Score {
        var s = self
        s.intro = c.intro
        s.body = c.body
        s.seams = c.seams
        s.length = c.length
        s.count()
        return s
    }

    static let silent = Score()
    private init() {
        reel = nil
        hit = nil
        length = 0
        wait = 0
        first = ([], [], [])
        pulse = []
    }

    /// The first cut: `cuts` were placed on `beats`, and one of them is the drop.
    init(_ reel: Reel, _ parts: [Part], beats: [Beat] = [], cuts: [Double]? = nil, drop: Int? = nil, heard: Bool = true)
    {
        let cuts = cuts ?? [0, parts.map(\.length).reduce(0, +)]
        self.reel = reel
        self.beats = beats
        length = cuts.last ?? 0
        wait = heard ? 0 : 0.9
        let at = drop.map { Self.track(parts, cuts[$0]) }
        hit = at
        if let at, let k = parts.firstIndex(where: { $0.from <= at && at < $0.to }) {
            intro = Array(parts[..<k]) + [Part(from: parts[k].from, to: at)]
            body = [Part(from: at, to: parts[k].to)] + parts[(k + 1)...]
        } else {
            body = parts
        }
        first = (intro, body, beats)
        // The places it was cut on count as strong beats, so the first cut is always the best fit for the first order.
        let marks = cuts.dropFirst().dropLast().map { Beat(t: Self.track(parts, $0), s: 1) }
        pulse = (reel.beats.filter { b in !marks.contains { abs($0.t - b.t) < 0.05 } } + marks).sorted { $0.t < $1.t }
    }

    var parts: [Part] {
        (intro + body).reduce(into: []) {
            if let l = $0.last, abs(l.to - $1.from) < 1e-6 { $0[$0.count - 1].to = $1.to } else { $0.append($1) }
        }
    }
    var drop: Double { intro.map(\.length).reduce(0, +) }
    private static func track(_ parts: [Part], _ t: Double) -> Double {
        var at = 0.0
        for p in parts {
            if t < at + p.length { return p.from + t - at }
            at += p.length
        }
        return (parts.last?.to ?? 0) + t - at
    }
    /// The place in the track heard at a moment of the film.
    func track(_ t: Double) -> Double { Self.track(parts, t) }

    /// The same track cut again, for a film that lasts `total` and has the drop at `d`. Without a drop, only the length counts.
    /// `sharp`: the drop comes exactly then, even if the music has to start a little later or further on for it.
    func landing(at d: Double?, of total: Double, sharp: Bool = false) -> Score? {
        guard let reel else { return nil }
        var s = self
        s.seams = 0
        s.length = total
        func sum(_ p: [Part]) -> Double { p.map(\.length).reduce(0, +) }
        if let hit {
            guard let d else { return nil }
            if abs(sum(first.intro) - d) < 0.02 {
                s.intro = first.intro
            } else if d < 0.02 {
                s.intro = []
            } else {
                guard let r = reel.route(0, hit, d, wayIn: true, wait: wait) ?? reel.before(hit, d) else { return nil }
                s.intro = r.parts
                s.seams += r.cost
            }
            if sharp { s.shift(to: d) }
        }
        s.finish(first.body, sum(first.body))
        return s
    }
    /// The drop stays where it is in the music as cut now, or moves a little with the start, and the film lasts `total`.
    func lasting(_ total: Double, drop d: Double? = nil) -> Score {
        var s = self
        s.length = total
        if let d { s.shift(to: d) }
        s.finish(first.body, first.body.map(\.length).reduce(0, +))
        return s
    }
    /// With the build-up of the first cut.
    var plain: Score {
        var s = self
        s.intro = first.intro
        return s
    }
    /// Starts the music later or further on, so that the drop comes at exactly this time.
    private mutating func shift(to d: Double) {
        var over = drop - d
        guard abs(over) > 1e-6 else { return }
        if over < 0, !intro.isEmpty {
            intro[0].from += over
            return
        }
        while over > 0, let p = intro.first {
            if p.length > over {
                intro[0].from += over
                return
            }
            over -= p.length
            intro.removeFirst()
        }
    }
    /// Cuts everything from the drop on to the time that is left.
    private mutating func finish(_ plain: [Part], _ long: Double) {
        guard let reel else { return }
        let left = max(0, length - drop)
        let from = hit ?? 0
        if abs(long - left) < 0.06 {
            body = plain
        } else if let r = reel.route(from, reel.end, left, wayIn: false) {
            body = r.parts
            seams += r.cost
        } else {
            // Longer than leaving out and repeating passages can make it: play the track again from the start.
            body = [Part(from: from, to: reel.end)]
            var need = left - (reel.end - from)
            while need > 0.05 {
                body.append(Part(from: 0, to: min(reel.end, need)))
                need -= reel.end
            }
        }
        count()
    }
    /// Works out where the beats are in the film.
    private mutating func count() {
        if intro == first.intro, body == first.body {
            beats = first.beats
            return
        }
        var at = 0.0
        beats = []
        for p in parts {
            beats += pulse.filter { $0.t >= p.from && $0.t < p.to }.map { Beat(t: at + $0.t - p.from, s: $0.s) }
            at += p.length
        }
    }

    /// How long the parts are together. The ending may come a moment before or after the end of the film.
    private var long: Double { parts.map(\.length).reduce(0, +) }
    /// The finished sound, as long as the film.
    func pcm() -> PCM {
        reel == nil ? PCM() : piece(0, Int((abs(long - length) > 1 / Renderer.fps ? length : long) * PCM.rate))
    }
    func slice(_ a: Double, _ b: Double) -> PCM {
        let i = Int((a * PCM.rate).rounded())
        return piece(i, max(0, Int((b * PCM.rate).rounded()) - i))
    }
    /// How loud it is for a while.
    func rms(_ a: Double, _ b: Double) -> Float {
        let p = slice(max(0, a), min(b, length))
        return p.rms(0, p.seconds)
    }
    /// The finished sound from one sample on. Pieces taken one after another fit together exactly.
    private func piece(_ a: Int, _ count: Int) -> PCM {
        var out = PCM()
        out.l = [Float](repeating: 0, count: count)
        out.r = out.l
        guard let reel else { return out }
        let all = parts
        let b = a + count
        let swell = Int(0.006 * PCM.rate)
        let start = Int(0.02 * PCM.rate)
        let ebb = Int(0.012 * PCM.rate)
        var at = 0.0
        for (i, p) in all.enumerated() {
            // What is heard of this part, in samples of the film and of the track.
            let last = i == all.count - 1
            let on = Int((at + max(0, -p.from)) * PCM.rate)
            let from = max(0, Int(p.from * PCM.rate))
            let n = max(0, Int((last ? p.to : p.to + 0.012) * PCM.rate) - from)
            at += p.length
            let lo = max(a, on)
            let hi = min(b, on + n)
            if lo >= hi { continue }
            let up = i > 0 ? swell : p.from > 0.02 ? start : 0
            let skip = lo - on
            reel.play(from + skip, hi - lo, into: &out, at: lo - a) { k in
                let k = k + skip
                var g: Float = k < up ? Float(k) / Float(up) : 1
                if !last, n - 1 - k < ebb { g *= Float(n - 1 - k) / Float(ebb) }
                return g
            }
        }
        // The film may end before the music does: fade it then.
        if long - length > 1 / Renderer.fps {
            let end = Int(length * PCM.rate)
            let m = Int(0.5 * PCM.rate)
            for k in max(0, end - m - a)..<max(0, end - m - a, count) {
                let left = end - 1 - (a + k)
                let g = Float(max(0, left)) / Float(m)
                if left < m {
                    out.l[k] *= g
                    out.r[k] *= g
                }
            }
        }
        return out
    }
    /// How loud the music is on the whole.
    var loud: Float { reel?.songs[0].loud ?? 1 }
    /// The songs it really uses, for the credits.
    var songs: [URL] {
        guard let reel else { return [] }
        return parts.flatMap { reel.pieces($0.from, $0.to) }.compactMap(\.song.url).reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }
    /// The strong places of the track as they fall in the film.
    static func beats(_ reel: Reel, _ parts: [Part]) -> [Beat] {
        var at = 0.0
        var out: [Beat] = []
        for p in parts {
            out += reel.beats.filter { $0.t >= p.from && $0.t < p.to }.map { Beat(t: at + $0.t - p.from, s: $0.s) }
            at += p.length
        }
        return out
    }
}
