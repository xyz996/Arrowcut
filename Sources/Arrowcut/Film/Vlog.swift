import Foundation

/// Cuts a long video out of everything worth seeing, in the order it was filmed. Where a trailer picks single moments,
/// this leaves out what is bad or dull until the rest is as long as wanted, and never cuts anybody off.
enum Vlog {
    struct Cut: Hashable {
        var clip: Int, a: Double, b: Double
        var len: Double { b - a }
    }
    /// Seconds a part has to last. A long film has time to let things happen.
    private static func least(_ want: Double) -> Double { clamp(want / 40, 2.4, 5) }
    private static let fuss = 3.5  // what every part has to be worth beyond its length, against too many cuts

    /// The clips in the order they were filmed. If some don't say when that was, the names decide.
    static func order(_ info: [ClipInfo]) -> [Int] {
        guard info.allSatisfy({ $0.clip.made != nil }) else { return Array(info.indices) }
        return info.indices.sorted { (info[$0].clip.made!, $0) < (info[$1].clip.made!, $1) }
    }

    /// Stretches without a bad picture, and where each picture of them stands.
    private struct Run { var clip: Int, first: Int, last: Int }
    private static func runs(_ info: [ClipInfo], _ free: (Int, Double) -> Bool) -> [Run] {
        var out: [Run] = []
        for i in order(info) {
            let f = info[i].frames
            let long = info[i].clip.duration
            var from: Int?
            // Starting and stopping the camera is never worth showing.
            func ok(_ k: Int) -> Bool {
                !f[k].bad && (long < 6 || f[k].t > 0.5 && f[k].t < long - 0.8) && free(i, f[k].t)
            }
            for k in 0...f.count {
                if k < f.count, ok(k) {
                    from = from ?? k
                } else if let a = from {
                    if f[k - 1].t - f[a].t > 2.4 { out.append(Run(clip: i, first: a, last: k - 1)) }
                    from = nil
                }
            }
        }
        return out
    }
    /// How many seconds of a folder are worth showing.
    static func good(_ info: [ClipInfo], without skipped: Set<Int> = []) -> Double {
        runs(info) { c, _ in !skipped.contains(c) }.map {
            info[$0.clip].frames[$0.last].t - info[$0.clip].frames[$0.first].t
        }.reduce(0, +)
    }

    static func plan(
        _ info: [ClipInfo], _ taste: Taste, want: Double, skipped: Set<Int> = [], refused: [(Cut, Float)] = [],
        pinned: [Cut] = []
    ) -> [Cut] {
        let all = runs(info) { c, t in
            !skipped.contains(c) && !pinned.contains { $0.clip == c && t > $0.a - 0.15 && t < $0.b + 0.15 }
        }
        // What each picture is worth: how it looks, what happens, whether somebody speaks.
        var worth = info.indices.map { i in value(info[i], taste, i) }
        let every = all.flatMap { worth[$0.clip][$0.first...$0.last] }.map(Double.init)
        guard !every.isEmpty else { return [] }
        let mid = Float(Action.middle(every))
        let spread = max(0.1, Float(Action.middle(every, 0.85)) - mid)
        for i in info.indices {
            // Half of it is judged against the clip itself, so that every part of the day has its best bits in the film.
            let own = all.filter { $0.clip == i }.flatMap { worth[i][$0.first...$0.last] }.map(Double.init)
            let m = own.isEmpty ? mid : Float(Action.middle(own))
            for k in worth[i].indices { worth[i][k] = (worth[i][k] - mid - 0.5 * (m - mid)) / spread }
        }
        for (r, cost) in refused {
            let f = info[r.clip].frames
            for k in f.indices where f[k].t > r.a && f[k].t < r.b { worth[r.clip][k] -= cost * 1.5 }
        }

        let known = worth
        let least = least(want)
        func pick(_ bar: Float, most: Double = .infinity) -> [Cut] {
            all.flatMap { best(info[$0.clip], $0, known[$0.clip], bar, most, least) }
        }
        let left = max(0, want - pinned.map(\.len).reduce(0, +))
        func long(_ c: [Cut]) -> Double { c.map(\.len).reduce(0, +) }
        var lo: Float = -60
        var hi: Float = 60
        var cuts = left < 1 ? [] : pick(lo)
        if long(cuts) > left {
            // The longer the film, the longer it may stay with one thing.
            var most = clamp(6 + want / 60, 5, 40)
            while long(pick(lo, most: most)) < left { most *= 1.4 }
            for _ in 0..<26 {
                let m = (lo + hi) / 2
                if long(pick(m, most: most)) > left { lo = m } else { hi = m }
            }
            cuts = pick(lo, most: most)
            let less = pick(hi, most: most)
            if left - long(less) < long(cuts) - left, !less.isEmpty { cuts = less }
        }
        for i in cuts.indices { speak(&cuts, i, info, all, least) }
        fit(&cuts, left, info, all, worth, least)
        // What goes on right before or after a pinned part joins it without a jump.
        for i in cuts.indices {
            for p in pinned where p.clip == cuts[i].clip {
                if cuts[i].a > p.b, cuts[i].a - p.b < 0.6 { cuts[i].a = p.b }
                if p.a > cuts[i].b, p.a - cuts[i].b < 0.6 { cuts[i].b = p.a }
            }
        }
        // Pinned parts go where they belong in the day.
        let place = Dictionary(uniqueKeysWithValues: order(info).enumerated().map { ($1, $0) })
        return (cuts + pinned).sorted { (place[$0.clip]!, $0.a) < (place[$1.clip]!, $1.a) }
    }

    /// The best parts of a stretch if every second has to be worth at least `bar`. Only what somebody says may go on for
    /// longer than `most` seconds; of anything else the best stretch is enough.
    private static func best(_ c: ClipInfo, _ r: Run, _ worth: [Float], _ bar: Float, _ most: Double, _ least: Double)
        -> [Cut]
    {
        let f = c.frames
        let n = r.last - r.first + 1
        let step: Double = (f[r.last].t - f[r.first].t) / Double(max(1, n - 1))
        let need: Int = min(n, max(2, Int((least / step).rounded(.up))))
        let wide: Int = most.isFinite ? Int(most / step) : Int.max
        var sum: [Double] = [0]
        for k in r.first...r.last { sum.append(sum[sum.count - 1] + Double(worth[k] - bar) * step) }
        // value[j]: the most the first j pictures can be worth; from[j]: where the part that ends there begins.
        var value = [Double](repeating: 0, count: n + 1)
        var from = [Int](repeating: -1, count: n + 1)
        var top = -Double.infinity
        var start = 0
        for j in 1...n {
            value[j] = value[j - 1]
            guard j >= need else { continue }
            let i = j - need
            let t: Double = value[i] - sum[i]
            if t > top {
                top = t
                start = i
            }
            let v: Double = top + sum[j] - fuss
            if v > value[j] {
                value[j] = v
                from[j] = start
            }
        }
        var out: [Cut] = []
        var j = n
        while j > 0 {
            guard from[j] >= 0 else {
                j -= 1
                continue
            }
            var a = from[j]
            var b = j
            let from = f[r.first + a].t
            let to = f[r.first + b - 1].t
            let spoken = c.talk?.contains { $0.from < to && $0.to > from } ?? false
            j = a
            if b - a > wide, !spoken {
                var top = -Double.infinity
                var at = a
                for k in a...(b - wide) {
                    let v: Double = sum[k + wide] - sum[k]
                    if v > top {
                        top = v
                        at = k
                    }
                }
                a = at
                b = at + wide
            }
            out.append(Cut(clip: r.clip, a: f[r.first + a].t, b: f[r.first + b - 1].t))
        }
        return out.reversed()
    }

    private static func value(_ c: ClipInfo, _ taste: Taste, _ i: Int) -> [Float] {
        var v = c.frames.indices.map { k -> Float in
            let f = c.frames[k]
            return f.score + 0.6 * taste.theme[i][k] + 0.5 * f.action - 2 * taste.gloom(c.frames[k...k])
        }
        for m in c.moments {
            for k in c.frames.indices where c.frames[k].t > m.from - 1.5 && c.frames[k].t < m.to + 0.8 {
                v[k] += 0.7 * m.power * (taste.kinds[m.kind] ?? 1)
            }
        }
        for t in c.talk ?? [] {
            for k in c.frames.indices where c.frames[k].t > t.from - 0.3 && c.frames[k].t < t.to + 0.3 { v[k] += 1.2 }
        }
        return Action.smooth(Action.smooth(v))
    }
    /// The stretch without bad pictures that a part lies in, and how far its neighbours in the film reach.
    private static func room(_ cuts: [Cut], _ i: Int, _ info: [ClipInfo], _ all: [Run]) -> (Double, Double) {
        let c = cuts[i]
        let f = info[c.clip].frames
        guard
            let r = all.first(where: { $0.clip == c.clip && f[$0.first].t <= c.a + 0.01 && f[$0.last].t >= c.b - 0.01 })
        else { return (c.a, c.b) }
        var lo = f[r.first].t
        var hi = f[r.last].t
        for (k, x) in cuts.enumerated() where k != i && x.clip == c.clip {
            if x.b <= c.a + 0.01 { lo = max(lo, x.b) } else if x.a >= c.b - 0.01 { hi = min(hi, x.a) }
        }
        return (lo, hi)
    }
    /// Lets people finish: a cut in the middle of what somebody says moves to where they begin or stop.
    private static func speak(_ cuts: inout [Cut], _ i: Int, _ info: [ClipInfo], _ all: [Run], _ least: Double) {
        guard let talk = info[cuts[i].clip].talk else { return }
        let (lo, hi) = room(cuts, i, info, all)
        for t in talk where t.from < cuts[i].b - 0.1 && t.to > cuts[i].b + 0.05 {
            let on = min(hi, t.to + 0.2)
            if t.to - cuts[i].b < 10 || t.from - 0.2 - cuts[i].a < least {
                cuts[i].b = on
            } else {
                cuts[i].b = t.from - 0.2
            }
        }
        for t in talk where t.from < cuts[i].a - 0.05 && t.to > cuts[i].a + 0.1 {
            let on = max(lo, t.from - 0.2)
            if cuts[i].a - t.from < 10 || cuts[i].b - t.to - 0.2 < least {
                cuts[i].a = on
            } else {
                cuts[i].a = t.to + 0.2
            }
        }
    }
    /// Adds the best or takes away the dullest quarter seconds at the ends of parts until the length is right.
    private static func fit(
        _ cuts: inout [Cut], _ want: Double, _ info: [ClipInfo], _ all: [Run], _ worth: [[Float]], _ least: Double
    ) {
        guard !cuts.isEmpty else { return }
        let rooms = cuts.indices.map { room(cuts, $0, info, all) }
        func at(_ c: Int, _ t: Double) -> Float {
            let w = info[c].window(t, t)
            return worth[c][clamp(w.startIndex, 0, worth[c].count - 1)]
        }
        func spoken(_ c: Int, _ t: Double) -> Bool {
            info[c].talk?.contains { t > $0.from - 0.15 && t < $0.to + 0.15 } ?? false
        }
        var off = want - cuts.map(\.len).reduce(0, +)
        var guardrail = 0
        while abs(off) > 1 / Renderer.fps, guardrail < 40000 {
            guardrail += 1
            let q = min(0.25, abs(off))
            var best: (Float, Int, Bool)?
            for i in cuts.indices {
                let c = cuts[i]
                if off > 0 {
                    if c.b + q <= rooms[i].1 {
                        let v = at(c.clip, c.b + q)
                        if v > best?.0 ?? -.infinity, !spoken(c.clip, c.b + q) { best = (v, i, true) }
                    }
                    if c.a - q >= rooms[i].0 {
                        let v = at(c.clip, c.a - q)
                        if v > best?.0 ?? -.infinity, !spoken(c.clip, c.a - q) { best = (v, i, false) }
                    }
                } else if c.len - q >= least {
                    let v = -at(c.clip, c.b)
                    let w = -at(c.clip, c.a)
                    if v > best?.0 ?? -.infinity, !spoken(c.clip, c.b - q / 2) { best = (v, i, true) }
                    if w > best?.0 ?? -.infinity, !spoken(c.clip, c.a + q / 2) { best = (w, i, false) }
                }
            }
            guard let (_, i, end) = best else { break }
            let d = off > 0 ? q : -q
            if end { cuts[i].b += d } else { cuts[i].a -= d }
            off -= d
        }
        // Two parts that now touch are one.
        var out: [Cut] = []
        for c in cuts {
            if let l = out.last, l.clip == c.clip, abs(l.b - c.a) < 0.02 {
                out[out.count - 1].b = c.b
            } else {
                out.append(c)
            }
        }
        cuts = out
    }

    /// Whole film frames, and long parts as several shots that run on into each other, so that each can be changed alone.
    static func shots(_ cuts: [Cut], _ info: [ClipInfo]) -> [Cut] {
        cuts.flatMap { c -> [Cut] in
            let frames = Int((min(c.len, info[c.clip].clip.duration - c.a) * Renderer.fps + 0.01).rounded(.down))
            let n = c.len > 16 ? Int((c.len / 10).rounded()) : 1
            var a = c.a
            return (0..<n).map { k in
                let f = frames * (k + 1) / n - frames * k / n
                let b = a + Double(f) / Renderer.fps
                defer { a = b }
                return Cut(clip: c.clip, a: a, b: b)
            }
        }
    }
}
