import AVFoundation
import Accelerate

/// 48 kHz stereo audio, one array per channel.
struct PCM: Sendable {
    static let rate = 48000.0
    var l: [Float] = [], r: [Float] = []
    var count: Int { l.count }
    var seconds: Double { Double(count) / Self.rate }
    init() {}
    init(seconds: Double) {
        l = .init(repeating: 0, count: Int(seconds * Self.rate))
        r = l
    }

    static func load(_ url: URL, from: Double = 0, length: Double? = nil) async throws -> PCM {
        let a = AVURLAsset(url: url)
        guard let t = try await a.loadTracks(withMediaType: .audio).first else { return PCM() }
        // A busy Mac can break off in the middle of a file. Half a song would give another film, so it's read again.
        var trouble: Error?
        for turn in 0..<4 {
            if turn > 0 { try await Task.sleep(for: .milliseconds(150 * turn)) }
            let rd = try AVAssetReader(asset: a)
            let o = AVAssetReaderTrackOutput(
                track: t,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: rate,
                    AVNumberOfChannelsKey: 2,
                ])
            rd.add(o)
            if let length {
                rd.timeRange = CMTimeRange(
                    start: CMTime(seconds: from, preferredTimescale: 48000),
                    duration: CMTime(seconds: length, preferredTimescale: 48000))
            }
            guard rd.startReading() else {
                trouble = rd.error
                continue
            }
            var p = PCM()
            while let s = o.copyNextSampleBuffer() {
                guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
                let n = CMBlockBufferGetDataLength(b) / 4
                var v = [Float](repeating: 0, count: n)
                CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: &v)
                for i in stride(from: 0, to: n - 1, by: 2) {
                    p.l.append(v[i])
                    p.r.append(v[i + 1])
                }
            }
            if rd.status == .completed { return p }
            trouble = rd.error
        }
        throw AppError("Couldn't read the sound in \(url.lastPathComponent). \(trouble?.localizedDescription ?? "")")
    }
    func slice(_ a: Double, _ b: Double) -> PCM {
        let i = clamp(Int(a * Self.rate), 0, count)
        let j = clamp(Int(b * Self.rate), i, count)
        var p = PCM()
        p.l = Array(l[i..<j])
        p.r = Array(r[i..<j])
        return p
    }
    func rms(_ a: Double, _ b: Double) -> Float {
        let i = clamp(Int(a * Self.rate), 0, count)
        let j = clamp(Int(b * Self.rate), i, count)
        guard j > i else { return 0 }
        return (vDSP.meanSquare(l[i..<j]) / 2 + vDSP.meanSquare(r[i..<j]) / 2).squareRoot()
    }
    mutating func add(_ p: PCM, at t: Double, gain: Float) {
        let o = Int(t * Self.rate)
        for i in 0..<p.count where o + i < count && o + i >= 0 {
            l[o + i] += p.l[i] * gain
            r[o + i] += p.r[i] * gain
        }
    }
    mutating func fade(in a: Double, out b: Double) {
        let n = min(count, Int(a * Self.rate))
        let m = min(count, Int(b * Self.rate))
        for i in 0..<n {
            let g = Float(i) / Float(n)
            l[i] *= g
            r[i] *= g
        }
        for i in 0..<m {
            let g = Float(i) / Float(m)
            l[count - 1 - i] *= g
            r[count - 1 - i] *= g
        }
    }
    /// Half speed, one octave down: hooves turn into thunder.
    func slowed(_ speed: Double) -> PCM {
        guard speed != 1, count > 1 else { return self }
        let n = Int(Double(count) / speed)
        var p = PCM()
        p.l.reserveCapacity(n)
        p.r.reserveCapacity(n)
        for i in 0..<n {
            let x = Double(i) * speed
            let k = min(Int(x), count - 2)
            let f = Float(x - Double(k))
            p.l.append(l[k] * (1 - f) + l[k + 1] * f)
            p.r.append(r[k] * (1 - f) + r[k + 1] * f)
        }
        return p
    }
    /// Runs through the sound at a changing speed: `place` tells which second of it is heard when.
    func following(_ seconds: Double, _ place: (Double) -> Double) -> PCM {
        guard count > 1 else { return self }
        let n = Int((seconds * Self.rate).rounded())
        let step = 96
        var p = PCM(count: n)
        var a = place(0)
        for i in stride(from: 0, to: n, by: step) {
            let b = place(Double(i + step) / Self.rate)
            for j in 0..<min(step, n - i) {
                let x = (a + (b - a) * Double(j) / Double(step)) * Self.rate
                guard x >= 0, x < Double(count - 1) else { continue }
                let k = Int(x)
                let f = Float(x - Double(k))
                p.l[i + j] = l[k] * (1 - f) + l[k + 1] * f
                p.r[i + j] = r[k] * (1 - f) + r[k + 1] * f
            }
            a = b
        }
        return p
    }
    func biquad(_ c: [Double]) -> PCM {
        func run(_ x: [Float]) -> [Float] {
            var y = x
            var a = 0.0
            var b = 0.0
            for i in x.indices {
                let v = Double(x[i])
                let o = c[0] * v + a
                a = c[1] * v - c[3] * o + b
                b = c[2] * v - c[4] * o
                y[i] = Float(o)
            }
            return y
        }
        var p = PCM()
        p.l = run(l)
        p.r = run(r)
        return p
    }
    static func highpass(_ f: Double) -> [Double] {
        let w = 2 * .pi * f / rate
        let q = sin(w) / 1.4142
        let c = cos(w)
        let a = 1 + q
        return [(1 + c) / 2 / a, -(1 + c) / a, (1 + c) / 2 / a, -2 * c / a, (1 - q) / a]
    }
}

struct Beat: Sendable, Equatable, Codable {
    var t: Double
    var s: Float
}

enum Music {
    static let hop = 480
    static func beats(_ p: PCM) -> [Beat] { listen(p, bands: false).beats }
    /// The beats, and how loud each part of the spectrum is a hundred times a second.
    static func listen(_ p: PCM, bands want: Bool = true) -> (beats: [Beat], bands: [[Float]]) {
        let n = 2048
        let half = n / 2
        guard p.count > n * 2, let fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self) else {
            return ([], [])
        }
        let win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        var prev = [Float](repeating: 0, count: half)
        var flux: [Float] = []
        var bands: [[Float]] = []
        // 40 bands from 60 Hz to 8 kHz, each a fixed musical step wide.
        let edges = (0...40).map { Int(60 * pow(8000 / 60, Double($0) / 40) * Double(n) / PCM.rate) }
        let ranges = zip(edges, edges.dropFirst()).map { $0..<max($0 + 1, $1) }
        var re = [Float](repeating: 0, count: half)
        var im = re
        var mag = re
        for s in stride(from: 0, to: p.count - n, by: hop) {
            var x = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let v: Float = p.l[s + i] + p.r[s + i]
                x[i] = v * win[i]
            }
            re.withUnsafeMutableBufferPointer { rp in
                im.withUnsafeMutableBufferPointer { ip in
                    var sp = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    x.withUnsafeBytes {
                        vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &sp, 1, vDSP_Length(half))
                    }
                    fft.forward(input: sp, output: &sp)
                    vDSP.absolute(sp, result: &mag)
                }
            }
            var f: Float = 0
            for k in 1..<half {
                let v = log1p(mag[k])
                f += max(0, v - prev[k]) * (k < 12 ? 6 : 1)
                prev[k] = v
            }
            flux.append(f)
            if want { bands.append(ranges.map { r in vDSP.mean(prev[r]) }) }
        }
        let top = flux.sorted()[Int(Double(flux.count) * 0.995)]
        var out: [Beat] = []
        for i in 2..<max(3, flux.count - 2)
        where flux[i] == flux[max(0, i - 12)...min(flux.count - 1, i + 12)].max()! && flux[i] > top * 0.22 {
            out.append(Beat(t: (Double(i * hop) + Double(n) / 2) / PCM.rate, s: min(1, flux[i] / top)))
        }
        return (out, bands)
    }

    /// The longest film whose music is worked out in one go.
    static let whole = 180.0

    /// A song without the silence at its end.
    static func song(_ src: PCM, _ u: URL? = nil) -> Song {
        // The very end of an MP3 comes out up to half a picture longer or shorter from one time to the next, and the film
        // with it. Ending on the whole picture before that gives the same film every time.
        var end = max(0, (src.seconds * Renderer.fps - 0.1).rounded(.down) / Renderer.fps)
        let peak = src.rms(0, end)
        while end > 2, src.rms(end - 0.25, end) < peak * 0.02 { end -= 0.25 }
        return Song(src.slice(0, end), u)
    }
    /// The music for these settings, at least this long. When one song isn't enough, others of the same kind follow it,
    /// and a track of the user's own begins again. A vlog has quiet stretches in between, for its own sound.
    static func reel(_ s: Settings, atLeast want: Double) async throws -> Reel {
        guard let u = s.customMusic ?? s.template.track?.url else {
            throw AppError("The soundtrack is missing from the app.")
        }
        guard FileManager.default.fileExists(atPath: u.path) else {
            throw AppError("“\(u.lastPathComponent)” isn't where it was. Put it back, or choose it again under Sound.")
        }
        guard let p = try? await PCM.load(u), p.seconds > 1 else {
            throw AppError("“\(u.lastPathComponent)” can't be played. Choose another music file.")
        }
        var songs = [song(p, u)]
        if s.customMusic == nil, songs[0].pcm.seconds < want {
            for t in s.template.tracks.dropFirst() {
                try Task.checkCancellation()
                if let u = t.url, let p = try? await PCM.load(u) { songs.append(song(p, u)) }
            }
        }
        return Reel(songs, atLeast: want, rest: s.template == .vlog ? 40 : 0)
    }

    /// Fits a track to the length: keeps its opening and its real ending, joined on two strong hits.
    static func fit(_ reel: Reel, to want: Double) -> [Part] {
        let all = reel.beats
        let d = reel.end
        if d <= want + 2 { return [Part(from: 0, to: d)] }
        let heads = all.filter { $0.t > want * 0.34 && $0.t < want * 0.52 }
        let tails = all.filter { $0.t > d - want * 0.7 && $0.t < d - want * 0.44 }
        var best: (Float, Double, Double) = (-1, want * 0.42, d - want * 0.58)
        for h in heads {
            for t in tails where t.t > h.t {
                let miss = abs(h.t + d - t.t - want)
                let v = h.s * 0.6 + t.s - Float(miss) * 0.25
                if v > best.0 { best = (v, h.t, t.t) }
            }
        }
        // The analysis window centres on a hit, so join a touch earlier to keep its attack.
        return [Part(from: 0, to: best.1 - Reel.lead), Part(from: best.2 - Reel.lead, to: d)]
    }
}
