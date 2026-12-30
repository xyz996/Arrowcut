import AVFoundation
import Accelerate

/// Mixes and masters the sound of a film into a file, piece by piece, so that an hour needs no more memory than a minute.
enum Mixer {
    /// The mix at -14 LUFS, exactly as long as the film.
    static func write(
        _ shots: [Shot], _ info: [ClipInfo], _ s: Settings, _ score: Score, to url: URL,
        tell: @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let tmp = FileManager.default.temporaryDirectory
        let a = tmp.appendingPathComponent("arrowcut-\(UUID().uuidString).raw")
        let b = tmp.appendingPathComponent("arrowcut-\(UUID().uuidString).raw")
        defer { for u in [a, b] { try? FileManager.default.removeItem(at: u) } }
        let raw = try Sink(a)
        var loud = Loudness()
        try await mix(shots, info, s, score) { p, part in
            loud.hear(p)
            try raw.write(p)
            tell(part * 0.8)
        }
        try raw.close()
        // Loudness and peaks depend on each other, so this goes round twice. Where short bangs are far louder than the rest,
        // such as arrows hitting beside a quiet voice, it takes a few more rounds until the rest is loud enough.
        let mid = try Sink(b)
        var after = Loudness()
        try master(a, gain: loud.lufs) { p in
            after.hear(p)
            try mid.write(p)
        }
        try mid.close()
        tell(0.9)
        let f = AVAudioFormat(standardFormatWithSampleRate: PCM.rate, channels: 2)!
        var from = b
        var to = a
        var now = after.lufs
        for round in 1...6 {
            let file = try AVAudioFile(forWriting: url, settings: f.settings)
            let again = try Sink(to)
            var out = Loudness()
            try master(from, gain: now) { p in
                guard p.count > 0 else { return }
                let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(p.count))!
                b.frameLength = AVAudioFrameCount(p.count)
                p.l.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: p.count) }
                p.r.withUnsafeBufferPointer { b.floatChannelData![1].update(from: $0.baseAddress!, count: p.count) }
                try file.write(from: b)
                out.hear(p)
                try again.write(p)
            }
            try again.close()
            let better = out.lufs - now
            if out.lufs > -15.5 || out.lufs < -60 || round > 1 && better < 0.2 { break }
            swap(&from, &to)
            now = out.lufs
            try Task.checkCancellation()
        }
    }

    /// Music and the clips' own sound, before mastering. Hands over one piece after another.
    static func mix(
        _ shots: [Shot], _ info: [ClipInfo], _ s: Settings, _ score: Score, _ put: (PCM, Double) throws -> Void
    ) async throws {
        let end = shots.last?.to ?? 0
        let music = s.usesMusic && score.reel != nil
        let own = s.naturalSound || !music
        let vlog = s.template == .vlog
        let under = music && vlog && own ? min(1, 0.032 / score.loud) : 1
        let alone = music && vlog && own ? min(1, 0.1 / score.loud) : 1
        var gain: Float?
        var voice: Float?
        for (i, sh) in shots.enumerated() {
            // Shots that go straight on from one another are heard as one, and long ones are done half a minute at a time.
            // A time-lapse is silent under music. Without music it keeps the sound of the place, at its own speed.
            let fast = sh.speed > 1
            let pace = min(1, sh.speed)
            let on = i > 0 && !fast && sh.follows(shots[i - 1])
            let off = i + 1 < shots.count && !fast && shots[i + 1].follows(sh)
            var at = sh.from
            while at < sh.to - 1e-6 {
                try Task.checkCancellation()
                let to = sh.to - at > 45 ? at + 30 : sh.to
                let first = at == sh.from
                let last = to == sh.to
                let len = to - at
                var x =
                    music
                    ? score.slice(at, to) : PCM(count: Int((to * PCM.rate).rounded()) - Int((at * PCM.rate).rounded()))
                var n = PCM()
                if own, info[sh.clip].clip.hasAudio, !(fast && music) {
                    let lead = first && !on ? 0 : 0.25 * pace
                    let a = sh.start + (at - sh.from) * pace
                    if sh.hit != nil {
                        // The string goes from a snap to a deep boom while the picture slows down.
                        let a = sh.source(at: at - sh.from)
                        let b = sh.source(at: to - sh.from)
                        let early = min(a, first ? 0 : 0.25)
                        if let p = try? await PCM.load(
                            info[sh.clip].clip.url, from: a - early, length: b - a + early + 0.05), p.count > 100
                        {
                            n = p.biquad(PCM.highpass(60)).following(len - (last ? sh.blackLead : 0)) {
                                sh.source(at: at - sh.from + $0) - a + early
                            }
                            n.fade(in: first ? 0.015 : 0, out: last ? 0.03 : 0)
                        }
                    } else if let p = try? await PCM.load(
                        info[sh.clip].clip.url, from: max(0, a - lead), length: len * pace + 0.05 + lead), p.count > 100
                    {
                        n = p.biquad(PCM.highpass(pace < 1 ? 60 : 130)).slowed(pace)
                        if lead > 0 { n = n.slice(min(a, lead) / pace, n.seconds) }
                        n = n.slice(0, len - (last ? sh.blackLead : 0))
                        n.fade(in: first && !on ? 0.015 : 0, out: last && !off ? 0.03 : 0)
                    }
                }
                if vlog {
                    // The voice stays as it was spoken; only whole shots are brought to the same level, and wind and hooves stay
                    // below it. Bangs are held down first, or they would decide how loud everything else is.
                    let a = sh.hit == nil ? sh.start + (at - sh.from) * pace : sh.source(at: at - sh.from)
                    let b = sh.hit == nil ? a + len * pace : sh.source(at: to - sh.from)
                    let spoken =
                        (info[sh.clip].talk ?? []).map { max(0, min(b, $0.to) - max(a, $0.from)) }.reduce(0, +)
                        > min(1, (b - a) * 0.15)
                    if n.count > 0 {
                        let l = n.peak
                        if l > 0.0015 { n.tame(l * 5) }
                    }
                    let l = n.count > 0 ? n.peak : 0
                    let heard = l > 0.0015
                    let g: Float = heard ? min((spoken ? 0.16 : 0.06) / l, spoken ? 16 : 8) : 1
                    let m = heard ? under : alone
                    if music {
                        x.ramp(from: gain ?? m, to: m, over: 0.8)
                        gain = m
                    }
                    if heard {
                        n.ramp(from: first && !on ? g : voice ?? g, to: g, over: 1)
                        x.add(n, at: 0, gain: 1)
                    }
                    voice = heard ? g : nil
                } else if n.count > 0 {
                    let bed = music ? clamp(x.rms(0, len) * 0.24, 0.012, 0.05) : 0.1
                    x.add(n, at: 0, gain: min(bed / max(n.rms(0, len), 1e-5), 10))
                }
                x.edge(at, of: end, in: 0.02, out: 0.9)
                try put(x, to / max(end, 0.01))
                at = to
            }
        }
    }

    /// Brings raw sound to the loudness target from the loudness it has, holding peaks under the ceiling.
    private static func master(
        _ url: URL, gain lufs: Double, target: Double = -14, ceiling: Float = 0.74, _ put: (PCM) throws -> Void
    ) throws {
        let g = Float(pow(10, clamp(target - lufs, -30, 24) / 20))
        let look: Float = 240
        let ahead = 9600
        let step = 480_000
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var x = PCM()
        var env: Float = 1
        var more = true
        while more || x.count > 0 {
            while more, x.count < step + ahead {
                let d = try f.read(upToCount: step * 8) ?? Data()
                if d.isEmpty { more = false } else { x.append(d, gain: g) }
            }
            let n = more ? step : x.count
            let all = x.count
            var need = [Float](repeating: 1, count: all)
            var hold: Float = 1
            for i in stride(from: all - 1, through: 0, by: -1) {
                let p = max(abs(x.l[i]), abs(x.r[i]))
                hold = min(p > ceiling ? ceiling / p : 1, hold + (1 - hold) / look)
                need[i] = hold
            }
            for i in 0..<n {
                env = need[i] < env ? need[i] : env + (need[i] - env) * 0.0004
                let k = min(env, need[i])
                x.l[i] *= k
                x.r[i] *= k
            }
            var out = PCM()
            out.l = Array(x.l[..<n])
            out.r = Array(x.r[..<n])
            x.l.removeFirst(n)
            x.r.removeFirst(n)
            try put(out)
            if n == 0 { break }
        }
    }

    /// Raw samples on disk, left and right in turn.
    private final class Sink {
        private let f: FileHandle
        init(_ u: URL) throws {
            guard FileManager.default.createFile(atPath: u.path, contents: nil) else {
                throw AppError("There is no room for the sound on this Mac's disk.")
            }
            f = try FileHandle(forWritingTo: u)
        }
        func write(_ p: PCM) throws {
            var v = [Float](repeating: 0, count: p.count * 2)
            for i in 0..<p.count {
                v[2 * i] = p.l[i]
                v[2 * i + 1] = p.r[i]
            }
            do { try v.withUnsafeBytes { try f.write(contentsOf: Data($0)) } } catch {
                throw AppError("There is no room for the sound on this Mac's disk.")
            }
        }
        func close() throws { try f.close() }
    }
}

/// Integrated loudness, ITU-R BS.1770 with gating, of sound that comes in pieces.
struct Loudness {
    private static let
        head = [1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585],
        tail = [1, -2, 1, -1.99004745483398, 0.99007225036621]
    private var state = [Double](repeating: 0, count: 8), tenths: [Double] = [], sum = 0.0, n = 0
    mutating func hear(_ p: PCM) {
        let h = Self.head
        let t = Self.tail
        let tenth = Int(0.1 * PCM.rate)
        for i in 0..<p.count {
            for c in 0..<2 {
                let v = Double(c == 0 ? p.l[i] : p.r[i])
                let k = c * 4
                let o = h[0] * v + state[k]
                state[k] = h[1] * v - h[3] * o + state[k + 1]
                state[k + 1] = h[2] * v - h[4] * o
                let y = t[0] * o + state[k + 2]
                state[k + 2] = t[1] * o - t[3] * y + state[k + 3]
                state[k + 3] = t[2] * o - t[4] * y
                sum += y * y
            }
            n += 1
            if n == tenth {
                tenths.append(sum)
                sum = 0
                n = 0
            }
        }
    }
    var lufs: Double {
        guard tenths.count > 4 else { return -70 }
        let e: [Double] = (0..<(tenths.count - 3)).map { (i: Int) -> Double in
            tenths[i..<(i + 4)].reduce(0, +) / (0.4 * PCM.rate)
        }
        func db(_ v: [Double]) -> Double {
            v.isEmpty ? -70 : -0.691 + 10 * log10(max(v.reduce(0, +) / Double(v.count), 1e-10))
        }
        let g = e.filter { db([$0]) > -70 }
        let t = db(g) - 10
        return db(g.filter { db([$0]) > t })
    }
}

extension PCM {
    func write(_ url: URL) throws {
        let f = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
        let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(max(count, 1)))!
        b.frameLength = AVAudioFrameCount(count)
        l.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: count) }
        r.withUnsafeBufferPointer { b.floatChannelData![1].update(from: $0.baseAddress!, count: count) }
        try AVAudioFile(forWriting: url, settings: f.settings).write(from: b)
    }
    init(count: Int) {
        l = .init(repeating: 0, count: max(0, count))
        r = l
    }
    mutating func append(_ d: Data, gain g: Float) {
        d.withUnsafeBytes { raw in
            let v = raw.bindMemory(to: Float.self)
            l.reserveCapacity(l.count + v.count / 2)
            r.reserveCapacity(r.count + v.count / 2)
            for i in stride(from: 0, to: v.count - 1, by: 2) {
                l.append(v[i] * g)
                r.append(v[i + 1] * g)
            }
        }
    }
    /// How loud the louder parts are, so that pauses between words don't count.
    var peak: Float {
        let v = stride(from: 0.0, to: max(0.1, seconds - 0.3), by: 0.4).map { rms($0, $0 + 0.4) }.sorted()
        return v.isEmpty ? 0 : v[Int(Double(v.count - 1) * 0.85)]
    }
    /// Holds everything under a ceiling, without a click: it goes down shortly before a peak and comes back after it.
    mutating func tame(_ ceiling: Float) {
        var need = [Float](repeating: 1, count: count)
        var hold: Float = 1
        var env: Float = 1
        for i in stride(from: count - 1, through: 0, by: -1) {
            let p = max(abs(l[i]), abs(r[i]))
            hold = min(p > ceiling ? ceiling / p : 1, hold + (1 - hold) / 240)
            need[i] = hold
        }
        for i in 0..<count {
            env = need[i] < env ? need[i] : env + (need[i] - env) * 0.0008
            let k = min(env, need[i])
            l[i] *= k
            r[i] *= k
        }
    }
    /// Goes from one level to another in the first `t` seconds and stays there.
    mutating func ramp(from a: Float, to b: Float, over t: Double) {
        let n = max(1, Int(t * Self.rate))
        if a == 1, b == 1 { return }
        let step: Float = (b - a) / Float(n)
        for i in 0..<count {
            let g: Float = i < n ? a + step * Float(i) : b
            l[i] *= g
            r[i] *= g
        }
    }
    /// Fades the start and the end of a film; this piece of it begins at `t`.
    mutating func edge(_ t: Double, of end: Double, in a: Double, out b: Double) {
        let from = Int((t * Self.rate).rounded())
        let total = Int((end * Self.rate).rounded())
        let n = Int(a * Self.rate)
        let m = min(total, Int(b * Self.rate))
        if from < n {
            for i in 0..<min(count, n - from) {
                let g = Float(from + i) / Float(n)
                l[i] *= g
                r[i] *= g
            }
        }
        let first = max(0, total - m - from)
        guard first < count else { return }
        for i in first..<count {
            let left: Int = max(0, total - 1 - from - i)
            let g = Float(left) / Float(m)
            l[i] *= g
            r[i] *= g
        }
    }
}
