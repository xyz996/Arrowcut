import Accelerate
import Foundation

/// One piece of footage chosen to fill one gap in the film.
struct Take: Hashable, Sendable, Codable, Paced {
    var clip: Int  // index into [ClipInfo]
    var a: Double  // source seconds
    var len: Double
    var speed: Double
    var seen: Int  // the frame in the middle
    var person: Bool
    var kind: Moment.Kind?
    var hit: Double? = nil  // the moment it slows down for; `speed` is the average then
    var start: Double { a }
    /// How long it is on screen.
    var lasts: Double { film(at: a + len) }
    /// Slows down for a moment, if that is in it, or runs evenly.
    mutating func bend(_ t: Double?) {
        hit = t.flatMap { $0 > a + 0.02 && $0 < a + len - 0.02 ? $0 : nil }
        speed = 1
        if hit != nil { speed = len / lasts }
    }
    func overlaps(_ o: Take, by slack: Double = 0) -> Bool {
        clip == o.clip && a < o.a + o.len + slack && o.a < a + len + slack
    }
}

/// What a folder of footage is about, worked out once.
struct Taste: Sendable {
    let theme: [[Float]], kinds: [Moment.Kind: Float], usual: Float
    init(_ info: [ClipInfo]) {
        // What the footage is about earns a bonus, and more so when few clips show it:
        // the one gallop matters more than the tenth practice draw.
        func rare(_ has: (ClipInfo) -> Bool) -> Float {
            1 + 0.8 * (1 - Float(info.filter(has).count) / Float(info.count))
        }
        let topic = Kit.topicLabels(info)
        let worth = topic.map { t in rare { $0.labels.contains { $0.0 == t && $0.1 > 0.3 } } }
        theme = info.map { $0.frames.map { f in zip(topic, worth).map { (f.labels[$0] ?? 0) * $1 }.max() ?? 0 } }
        // Dark next to the rest of the footage, not dark as such: a night shoot is judged against itself.
        usual = Float(Action.middle(info.flatMap { $0.frames.map { Double($0.shade) } })) * 0.62
        var k: [Moment.Kind: Float] = [:]
        for m in [Moment.Kind.aim, .near, .ride, .burst] { k[m] = rare { $0.moments.contains { $0.kind == m } } }
        kinds = k
    }
    func gloom(_ w: ArraySlice<FrameInfo>) -> Float {
        let m = Analyzer.mean(w.map(\.shade))
        return m < usual ? (usual - m) / usual : 0
    }
}

/// The film before it is made: the cut points, the take in each gap, and what the user has decided about them.
struct Board: Sendable {
    struct Slot: Identifiable, Equatable, Sendable, Codable {
        let id: Int
        var take: Take
        var pinned = false
        var exact = false  // cut from-to by hand: shown exactly like that
        // Moving shots around trims them to the beat; these are what a shot goes back to.
        var home: Take  // the footage as it was chosen
        var want: Double  // how long the shot would like to be on screen
        var at: Double  // the place in the music it was chosen for
        init(id: Int, take: Take, pinned: Bool, exact: Bool = false, want: Double, at: Double) {
            self.id = id
            self.take = take
            self.pinned = pinned
            self.exact = exact
            home = take
            self.want = want
            self.at = at
        }
    }
    let info: [ClipInfo], s: Settings
    private(set) var score: Score  // the music, cut to fit
    private let taste: Taste
    private(set) var cuts: [Double]
    private(set) var drop: Int?  // the slot that starts on the drop
    private(set) var slots: [Slot] = []
    private(set) var skipped: Set<Int> = []  // clips the user doesn't want
    private var refused: [Refusal] = []
    struct Refusal: Equatable, Sendable, Codable { var take: Take, cost: Float }
    private var alike: [[[Float]]] = []  // how much each part of the footage looks like the take in each slot

    init(_ info: [ClipInfo], _ s: Settings, cuts: [Double], drop: Int?, score: Score) {
        self.info = info
        self.s = s
        self.cuts = cuts
        self.drop = drop
        self.score = score
        taste = Taste(info)
        fill()
    }
    /// A vlog: what is worth seeing, in the order it was filmed, about as long as wanted.
    init(vlog info: [ClipInfo], _ s: Settings, want: Double) throws {
        self.info = info
        self.s = s
        score = .silent
        taste = Taste(info)
        cuts = [0]
        let plan = Vlog.shots(Vlog.plan(info, taste, want: want), info)
        guard !plan.isEmpty else { throw AppError("There is nothing in these clips that is good enough to show.") }
        string(plan, [:])
    }
    /// The vlog's own music, once it is known how long the film is.
    mutating func hear(_ reel: Reel) {
        let whole = [Part(from: 0, to: reel.end)]
        score = Score(reel, whole, beats: Score.beats(reel, whole))
        score = score.landing(at: nil, of: cuts.last!) ?? score.lasting(cuts.last!)
    }
    /// Puts the parts of a vlog one after another. Shots that were there before stay as they are.
    private mutating func string(_ plan: [Vlog.Cut], _ old: [Vlog.Cut: Slot]) {
        var id = (slots.map(\.id).max() ?? -1) + 1
        var new: [Slot] = []
        cuts = [0]
        for c in plan {
            let blank = Take(clip: c.clip, a: c.a, len: c.len, speed: 1, seen: 0, person: false, kind: nil)
            let x = old[c] ?? Slot(id: id, take: take(blank, c.a, c.len), pinned: false, want: c.len, at: 0)
            if old[c] == nil { id += 1 }
            new.append(x)
            cuts.append(((cuts.last! + x.want) * Renderer.fps).rounded() / Renderer.fps)
        }
        slots = new
        alike = likenesses(slots.map(\.take))
    }
    /// Another vlog around the shots that are pinned.
    private mutating func replan() {
        let kept = slots.filter(\.pinned)
        let old = Dictionary(kept.map { (Vlog.Cut(clip: $0.take.clip, a: $0.take.a, b: $0.take.a + $0.take.len), $0) })
        { a, _ in a }
        let no = refused.map { (Vlog.Cut(clip: $0.take.clip, a: $0.take.a, b: $0.take.a + $0.take.len), $0.cost) }
        // The time pinned shots take in the film, which is not what they take of the clip if they are in slow motion.
        let slow = kept.map { $0.want - $0.take.len }.reduce(0, +)
        let found = Vlog.plan(
            info, taste, want: cuts.last! - slow, skipped: skipped, refused: no,
            pinned: old.keys.sorted { ($0.clip, $0.a, $0.b) < ($1.clip, $1.a, $1.b) })
        let plan = found.flatMap { old[$0] == nil ? Vlog.shots([$0], info) : [$0] }
        // With everything good in it already, there is no other version.
        guard !plan.isEmpty,
            plan != slots.map({ Vlog.Cut(clip: $0.take.clip, a: $0.take.a, b: $0.take.a + $0.take.len) })
        else { return }
        string(plan, old)
        if score.reel != nil { score = score.landing(at: nil, of: cuts.last!) ?? score.lasting(cuts.last!) }
    }

    // MARK: Saving

    /// One step of the storyboard, without the footage and the music it is about.
    struct State: Codable, Equatable, Sendable {
        var cuts: [Double], drop: Int?, slots: [Slot], skipped: Set<Int>, refused: [Refusal], music: Score.Cut
        /// The same step for footage in another order. Shots from clips that are gone get the clip -1.
        func following(_ m: [Int: Int]) -> State {
            var x = self
            for i in x.slots.indices {
                x.slots[i].take.clip = m[slots[i].take.clip] ?? -1
                x.slots[i].home.clip = m[slots[i].home.clip] ?? -1
            }
            x.skipped = Set(skipped.compactMap { m[$0] })
            x.refused = refused.compactMap { r in
                m[r.take.clip].map {
                    var r = r
                    r.take.clip = $0
                    return r
                }
            }
            return x
        }
        var gone: Int { slots.filter { $0.take.clip < 0 }.count }
        /// Makes up for small differences in footage that had to be watched again.
        mutating func adjust(to info: [ClipInfo]) {
            func near(_ t: inout Take) {
                if info.indices.contains(t.clip) { t.seen = clamp(t.seen, 0, info[t.clip].frames.count - 1) }
            }
            for i in slots.indices {
                near(&slots[i].take)
                near(&slots[i].home)
            }
            for i in refused.indices { near(&refused[i].take) }
            if skipped.count >= info.count { skipped = [] }
        }
        /// Whether it can be shown with this footage. A file that was damaged must not do any harm.
        func sound(_ info: [ClipInfo]) -> Bool {
            let n = slots.count
            guard n > 0, cuts.count == n + 1, cuts[0] == 0, zip(cuts, cuts.dropFirst()).allSatisfy({ $0 < $1 }),
                drop.map({ $0 >= 0 && $0 < n }) ?? true, Set(slots.map(\.id)).count == n
            else { return false }
            func fits(_ t: Take) -> Bool {
                guard t.clip >= 0 else { return true }
                guard t.clip < info.count, t.len > 0, t.speed > 0, t.a >= 0,
                    t.hit.map({ $0 > t.a && $0 < t.a + t.len }) ?? true
                else { return false }
                let c = info[t.clip]
                return t.a < c.clip.duration && t.a + t.len < c.clip.duration + 60 && c.frames.indices.contains(t.seen)
            }
            guard slots.allSatisfy({ fits($0.take) && fits($0.home) && $0.want > 0 && $0.want < 1e5 }),
                refused.allSatisfy({ fits($0.take) }), cuts[n] < 1e5
            else { return false }
            return skipped.count < info.count && skipped.allSatisfy { info.indices.contains($0) }
        }
    }
    var state: State {
        State(cuts: cuts, drop: drop, slots: slots, skipped: skipped, refused: refused, music: score.cut)
    }
    /// A saved storyboard, as it was. Shots whose clip is gone are replaced by the best there is now.
    init(_ info: [ClipInfo], _ s: Settings, _ x: State, score: Score) {
        self.info = info
        self.s = s
        self.score = score.reel == nil ? score : score.cut(x.music)
        taste = Taste(info)
        cuts = x.cuts
        drop = x.drop
        slots = x.slots
        skipped = x.skipped
        refused = x.refused
        var takes: [Take?] = slots.map { $0.take.clip < 0 ? nil : $0.take }
        alike = likenesses(takes)
        for i in heroes + slots.indices where takes[i] == nil {
            guard let t = best(i, takes) else { continue }
            takes[i] = t
            alike[i] = likeness(t)
            slots[i] = Slot(id: slots[i].id, take: t, pinned: false, want: slots[i].want, at: self.score.track(cuts[i]))
        }
        if x.gone > 0 { for i in slots.indices { settle(i) } }
    }
    /// Another step of the same storyboard.
    func at(_ x: State) -> Board {
        var b = self
        b.cuts = x.cuts
        b.drop = x.drop
        b.slots = x.slots
        b.skipped = x.skipped
        b.refused = x.refused
        if score.reel != nil { b.score = score.cut(x.music) }
        let known = Dictionary(slots.indices.map { (slots[$0].take, $0) }) { a, _ in a }
        b.alike = x.slots.map { n in known[n.take].map { alike[$0] } ?? [] }
        let new = b.alike.indices.filter { b.alike[$0].isEmpty }
        for (i, l) in zip(new, likenesses(new.map { x.slots[$0].take })) { b.alike[i] = l }
        return b
    }

    /// More than anything can earn, so what costs this much is used only when nothing else is left.
    private static let never: Float = 50

    /// The opening, the drop and the ending: they get the best footage.
    private var heroes: [Int] {
        let n = cuts.count - 1
        return [drop, n - 1, 0].compactMap { $0 }.filter { $0 < n }.reduce(into: []) {
            if !$0.contains($1) { $0.append($1) }
        }
    }
    private static func like(_ a: [Float], _ b: [Float]) -> Float { clamp((1.05 - dist(a, b)) / 0.5, 0, 1) }
    private func likeness(_ t: Take?) -> [[Float]] {
        guard let t else { return [] }
        let me = info[t.clip].frames[t.seen].print
        return info.map { c in stride(from: 0, to: c.frames.count, by: 2).map { Self.like(c.frames[$0].print, me) } }
    }
    /// The same for many takes, on all cores.
    private func likenesses(_ t: [Take?]) -> [[[Float]]] {
        var out = [[[Float]]](repeating: [], count: t.count)
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: t.count) { b[$0] = likeness(t[$0]) }
        }
        return out
    }
    /// Longer than this, a film has too many shots to weigh every one against every other.
    var long: Bool { cuts[cuts.count - 1] > 63 }

    /// Fills every gap that isn't pinned, then goes over the whole film again to improve each choice given its neighbours.
    private mutating func fill() {
        let n = cuts.count - 1
        let fixed = Set(slots.indices.filter { slots[$0].pinned })
        var takes: [Take?] = (0..<n).map { fixed.contains($0) ? slots[$0].take : nil }
        alike = takes.map(likeness)
        let order = (heroes + (0..<n).filter { !heroes.contains($0) }).filter { !fixed.contains($0) }
        for round in 0..<4 {
            var changed = false
            // The opening, the drop and the ending chose first and keep their pick.
            for i in order where round == 0 || !heroes.contains(i) {
                let t = best(i, takes)
                if t != takes[i] {
                    takes[i] = t
                    alike[i] = likeness(t)
                    changed = true
                }
            }
            if !changed || round == 3 { break }
        }
        let old = slots.count == n ? slots : nil
        for (i, t) in bends(takes) {
            takes[i] = t
            alike[i] = likeness(t)
        }
        slots = (0..<n).map { i in
            if fixed.contains(i) { return slots[i] }
            return Slot(
                id: old?[i].id ?? i, take: takes[i]!, pinned: false, want: old?[i].want ?? cuts[i + 1] - cuts[i],
                at: score.track(cuts[i]))
        }
        for i in fixed { settle(i) }
    }

    /// Strong beats, in seconds into a shot, where the thing it shows could happen.
    private func hits(_ from: Double, _ len: Double) -> [Double] {
        score.beats.filter { $0.t > from + len * 0.38 && $0.t < from + len * 0.78 }.sorted { $0.s > $1.s }.prefix(2).map
        { $0.t - from }
    }

    private func best(_ slot: Int, _ takes: [Take?], around: Take? = nil) -> Take? {
        func search(_ clip: Int?) -> (Float, Take)? {
            var top: (Float, Take)?
            weigh(slot, takes, around: around, only: clip) { v, t, _ in if top == nil || v > top!.0 { top = (v, t) } }
            return top
        }
        guard long, around == nil else { return search(nil)?.1 }
        // Every clip on its own, on all cores.
        var all = [(Float, Take)?](repeating: nil, count: info.count)
        all.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b
            DispatchQueue.concurrentPerform(iterations: info.count) { b[$0] = search($0) }
        }
        var top: (Float, Take)?
        for x in all { if let x, top == nil || x.0 > top!.0 { top = x } }
        return top?.1
    }

    /// Scores every piece of footage that could fill a gap, given the takes around it.
    /// `around` keeps to the same moment of the same clip. The last value handed over is the share of bad frames.
    private func weigh(
        _ slot: Int, _ takes: [Take?], around: Take? = nil, only: Int? = nil, _ each: (Float, Take, Float) -> Void
    ) {
        let len = cuts[slot + 1] - cuts[slot]
        let hero = heroes.contains(slot)
        let n = takes.count
        // Where in the shot the instant should land: on a strong beat if there is one, else a little past the middle.
        let hits = hits(cuts[slot], len)
        let faceless = takes.enumerated().filter { $0.offset != slot && $0.element?.person == false }.count * 7 >= n * 2
        let held = around.map(instant)
        // In a long film a shot has to stand out from the ones around it; all the others together count as much as in a
        // film of a minute, so that they never outweigh a bad picture.
        let long = long
        let far: Float = long ? Float(60 / cuts[n]) : 1
        let close = takes.indices.filter { $0 != slot && abs($0 - slot) < 4 && takes[$0] != nil }
        for (ci, c) in info.enumerated()
        where !skipped.contains(ci) && (around == nil || around!.clip == ci) && (only == nil || only == ci) {
            var pile: [Float] = []
            if long {
                pile = [Float](repeating: 0, count: (c.frames.count + 1) / 2)
                for o in takes.indices where abs(o - slot) > 3 && takes[o] != nil {
                    vDSP.add(pile, alike[o][ci], result: &pile)
                }
            }
            let canSlow = c.clip.fps >= 48 && len > 1.2 && s.template != .natural && (s.template != .fast || hero)
            let speed = canSlow ? 0.5 : 1
            let need = len * speed
            let room = max(0, c.clip.duration - need - 0.1)
            var starts: [(Double, Float)] = stride(from: 0.0, through: room, by: 0.5).map { ($0, 0) }
            for m in c.moments {
                for (k, h) in (hits + [len * 0.6]).enumerated() {
                    starts.append((clamp(m.t - h * speed, 0, room), k < hits.count ? 0.12 : 0))
                }
            }
            let turned = refused.filter { $0.take.clip == ci }
            let mine =
                long
                ? takes.enumerated().filter { $0.offset != slot && $0.element?.clip == ci }.map {
                    (abs($0.offset - slot), $0.element!)
                } : []
            for (a, onBeat) in starts {
                if let held, a > held || a + need < held { continue }
                let w = c.window(a, a + need)
                guard !w.isEmpty else { continue }
                let mid = (w.startIndex + w.endIndex) / 2
                let scores = w.map(\.score)
                var v: Float = Analyzer.mean(scores) * 0.7
                v += (scores.max() ?? 0) * 0.3
                let relevant = taste.theme[ci][w.startIndex..<w.endIndex].max() ?? 0
                v += relevant * (hero ? 0.6 : 0.3)

                // The moment has to be there from start to finish; half a draw is worse than none.
                var top: (Float, Moment.Kind)?
                for m in c.moments where m.to > a && m.from < a + need {
                    if m.from >= a - 0.05, m.to <= a + need + 0.05 {
                        // Build up to it, rather than letting go at once and then waiting for the cut.
                        let r = Float((m.t - a) / need)
                        let early = max(0, 0.45 - r) / 0.45
                        let g = m.power * (taste.kinds[m.kind] ?? 1) * (1 - 0.7 * early)
                        if g > top?.0 ?? 0 { top = (g, m.kind) }
                    } else if m.kind == .aim, m.t > a + need - 0.3, m.from < a + need - 0.2 {
                        v -= 0.6
                    }
                }
                if let top {
                    v += top.0 * (hero ? 1.5 : 1.1) * (0.6 + 0.8 * clamp(Analyzer.mean(w.map(\.beauty)), 0, 1)) + onBeat
                }
                let bad = Float(w.filter(\.bad).count) / Float(w.count)
                if bad > 0 { v -= 0.8 + 2.4 * min(1, bad * 3) }

                v -= taste.gloom(w) * (hero ? 3.2 : 2.0)

                let who = w.filter { $0.person != nil }.count * 2 > w.count
                if hero {
                    v += who ? 0.5 : -0.5
                    if canSlow { v += 0.35 }
                }
                if !who, relevant < 0.3 {
                    v -= 0.15
                    if faceless { v -= 0.9 }
                }
                if need > c.clip.duration { v -= Self.never / 2 }
                let me = Take(clip: ci, a: a, len: need, speed: speed, seen: mid, person: who, kind: top?.1)
                for r in turned where r.take.overlaps(me) { v -= r.cost > 2 ? Self.never : r.cost }
                if long {
                    v -= pile[mid / 2] * 0.32 * far
                    for (gap, t) in mine {
                        v -= gap == 1 ? 1.0 : (top?.1 == .ride ? 0.15 : 0.42) * (gap < 4 ? 1 : far)
                        if me.overlaps(t) { v -= Self.never } else if me.overlaps(t, by: 0.4) { v -= 2.5 }
                    }
                    for o in close {
                        let gap = abs(o - slot)
                        v -= alike[o][ci][mid / 2] * (gap == 1 ? 1.1 : gap == 2 ? 0.7 : 0.45)
                        if gap == 1, !who, !takes[o]!.person { v -= 0.5 }
                    }
                } else {
                    for (o, t) in takes.enumerated() where o != slot {
                        guard let t else { continue }
                        let gap = abs(o - slot)
                        let k = alike[o][ci][mid / 2]
                        v -= k * (gap == 1 ? 1.1 : gap == 2 ? 0.7 : gap == 3 ? 0.45 : 0.32)  // same place again
                        if t.clip == ci {
                            v -= gap == 1 ? 1.0 : top?.1 == .ride ? 0.15 : 0.42
                            // Never the same moment twice, however good it is, as long as there is anything else to show.
                            if me.overlaps(t) { v -= Self.never } else if me.overlaps(t, by: 0.4) { v -= 2.5 }
                        }
                        if gap == 1, !who, !t.person { v -= 0.5 }
                    }
                }
                each(v, me, bad)
            }
        }
    }

    // MARK: Decisions

    /// Other footage that would work in this gap, best first and each different from the last.
    /// Nothing already in the film, turned down earlier or marked bad is offered, and shots where something happens come first.
    func options(for i: Int, most: Int = 12) -> [Take] {
        let now = slots[i].take
        let rest = slots.map(\.take)
        let no = refused.filter { $0.cost > 2 }.map(\.take)
        var all: [(v: Float, t: Take)] = []
        weigh(i, rest) { v, t, bad in
            if bad == 0, !rest.contains(where: { $0.overlaps(t) }), !no.contains(where: { $0.overlaps(t) }) {
                all.append((v - 0.5 * alike[i][t.clip][t.seen / 2] - (t.kind == nil ? 1.2 : 0), t))
            }
        }
        all = Array(all.sorted { $0.v > $1.v }.prefix(240))
        var out: [Take] = []
        while out.count < most, let k = all.indices.max(by: { all[$0].v < all[$1].v }) {
            let t = all[k].t
            let me = info[t.clip].frames[t.seen].print
            out.append(t)
            all = all.compactMap { x in
                if x.t.overlaps(t, by: 0.2) || x.t.overlaps(now, by: 0) { return nil }
                return (
                    x.v - 0.6 * Self.like(info[x.t.clip].frames[x.t.seen].print, me) - (x.t.clip == t.clip ? 0.25 : 0),
                    x.t
                )
            }
        }
        return out
    }

    private mutating func put(_ t: Take, _ i: Int) {
        slots[i].take = t
        slots[i].home = t
        slots[i].exact = false
        slots[i].at = score.track(cuts[i])
        alike[i] = likeness(t)
        for k in slots.indices where k != i { settle(k) }
    }
    /// Gives up the trimmed-off part of a shot once another shot has taken it.
    private mutating func settle(_ i: Int) {
        if slots[i].home != slots[i].take,
            slots.indices.contains(where: { $0 != i && slots[$0].take.overlaps(slots[i].home) })
        {
            slots[i].home = slots[i].take
            slots[i].at = score.track(cuts[i])
        }
    }

    mutating func pin(_ i: Int) { slots[i].pinned.toggle() }
    /// A take the user chose by hand stays put from then on.
    mutating func use(_ t: Take, in i: Int) {
        put(t, i)
        slots[i].pinned = true
    }
    /// Turns a take down for good and puts the next best in its place.
    mutating func swap(_ i: Int) {
        guard let t = options(for: i, most: 1).first else { return }
        refused.append(Refusal(take: slots[i].take, cost: 3))
        put(t, i)
        slots[i].pinned = false
    }
    /// A new version of everything that isn't pinned. What was there can come back only if little else is left.
    mutating func another() {
        for x in slots where !x.pinned { refused.append(Refusal(take: x.take, cost: 1)) }
        if s.template == .vlog { replan() } else { fill() }
    }
    var canRemove: Bool { slots.count > 3 }
    /// How many shots show something bad.
    var poor: Int {
        slots.filter { x in
            let w = info[x.take.clip].window(x.take.a, x.take.a + x.take.len)
            return w.filter(\.bad).count * 5 > w.count
        }.count
    }
    /// Two shots that show the same moment, if there are any.
    var repeats: (Int, Int)? {
        for i in slots.indices {
            if let j = slots[..<i].firstIndex(where: { $0.take.overlaps(slots[i].take) }) { return (j, i) }
        }
        return nil
    }
    /// Takes a shot out. The one before or after it runs longer, so the film keeps its length and its cuts stay on the beat.
    /// A shot cut by hand goes with the time it brought, and never runs longer for another: the film gets shorter then.
    /// Returns the slot that grew.
    @discardableResult mutating func remove(_ i: Int) -> Int {
        guard canRemove else { return i }
        let n = slots.count
        func shorter() -> Int {
            let total = length(-slots[i].want)
            slots.remove(at: i)
            alike.remove(at: i)
            cuts.removeLast()
            if let d = drop { drop = i < d || d == n - 1 ? d - 1 : d }
            align(total)
            return min(i, n - 2)
        }
        if slots[i].exact || s.template == .vlog { return shorter() }
        func without(_ before: Bool) -> (Board, Int, Float) {
            // Slot i starts at cuts[i]. That cut goes, unless the shot after it moves up to it.
            var b = self
            let at = before ? i - 1 : i
            let stay = slots[before ? i - 1 : i + 1]
            let want = stay.want + slots[i].want
            b.cuts.remove(at: before ? i : i + 1)
            b.slots.remove(at: i)
            b.alike.remove(at: i)
            b.slots[at].want = want
            if let d = drop {
                b.drop = before ? (i == d ? nil : i < d ? d - 1 : d) : (i + 1 == d ? nil : i < d ? d - 1 : d)
            }
            // The same moment for longer if the clip has it, else something new.
            let rest = b.slots.map(\.take)
            if let t = b.best(at, rest, around: stay.take), b.clean(t, at) {
                b.put(stay.take.hit == nil ? t : b.bent(t, at) ?? t, at)
                return (b, at, 0)
            }
            if let t = b.best(at, rest) { b.put(t, at) }
            return (b, at, stay.pinned ? 2 : 1)
        }
        // The drop keeps its cut.
        var ways: [(Board, Int, Float)] = []
        if i > 0, !slots[i - 1].exact, i != drop || i == n - 1 { ways.append(without(true)) }
        if i < n - 1, !slots[i + 1].exact, i + 1 != drop || i == 0, ways.first?.2 != 0 { ways.append(without(false)) }
        guard let w = ways.min(by: { $0.2 < $1.2 }) else { return shorter() }
        // A shot can't run on for longer than its clip, and in a long film none should go on much longer than the others.
        // Nor should it show what is in the film already, when there is nothing else left to fill the gap with.
        let x = w.0.slots[w.1]
        let again = w.0.slots.enumerated().contains { $0.offset != w.1 && $0.element.take.overlaps(x.take) }
        if again || x.take.len > info[x.take.clip].clip.duration
            || long && (x.want > 3 * Action.middle(slots.map(\.want)) || !w.0.clean(x.take, w.1))
        {
            return shorter()
        }
        self = w.0
        return w.1
    }
    private func clean(_ t: Take, _ i: Int) -> Bool {
        let c = info[t.clip]
        return t.len <= c.clip.duration && !c.window(t.a, t.a + t.len).contains(where: \.bad)
            && !slots.enumerated().contains { $0.offset != i && $0.element.take.overlaps(t) }
    }

    // MARK: Cutting by hand

    /// The shortest shot that can be cut by hand, in film seconds.
    static let shortest = 0.3
    /// A piece of a clip, from `a` to `b` in its own time, as a whole number of film frames.
    /// With `hit` it slows down for that moment.
    func piece(_ clip: Int, _ a: Double, _ b: Double, speed: Double = 1, hit: Double? = nil) -> Take {
        let end = info[clip].clip.duration
        if let hit, hit > a + 0.02, hit < b - 0.02 {
            var t = Take(clip: clip, a: max(0, a), len: 0, speed: 1, seen: 0, person: false, kind: nil)
            t.hit = hit
            let most = (t.film(at: end) * Renderer.fps + 1e-6).rounded(.down)
            let n = clamp((t.film(at: b) * Renderer.fps).rounded(), min(most, Self.shortest * Renderer.fps), most)
            let x = take(t, t.a, t.source(at: n / Renderer.fps) - t.a)
            if x.hit != nil { return x }
        }
        let least = min(Self.shortest * speed, end)
        let a = clamp(a, 0, end - least)
        let most = ((end - a) / speed * Renderer.fps + 1e-6).rounded(.down)
        let n = clamp(((b - a) / speed * Renderer.fps).rounded(), min(most, Self.shortest * Renderer.fps), most)
        return take(
            Take(clip: clip, a: a, len: 0, speed: speed, seen: 0, person: false, kind: nil), a, n / Renderer.fps * speed
        )
    }
    /// The speeds a clip can run at: a time-lapse needs enough footage for at least a second.
    func speeds(_ clip: Int) -> [Double] { Pace.slow + [1] + Pace.fast.filter { info[clip].clip.duration >= $0 } }
    /// Makes a piece of a clip longer on both sides, as far as the footage is good. It goes on into bad footage only if
    /// it would be shorter than `least` otherwise.
    func grow(_ clip: Int, _ a: Double, _ b: Double, to want: Double, least: Double) -> (Double, Double) {
        let c = info[clip]
        let end = c.clip.duration
        var lo = 0.0
        var hi = end
        for f in c.frames where f.bad {
            if f.t < a { lo = max(lo, f.t + 0.1) } else if f.t > b { hi = min(hi, f.t - 0.1) }
        }
        lo = min(lo, a)
        hi = max(hi, b)
        let short = hi - lo < min(least, want)
        if short {
            lo = 0
            hi = end
        }
        let len = min(want, short ? max(least, b - a) : want, hi - lo)
        let from = clamp((a + b - len) / 2, lo, hi - len)
        return (from, from + len)
    }
    /// A good piece of a clip to begin with: its best part that isn't in the film yet, about as long as the other shots.
    func suggest(_ clip: Int) -> Take {
        let c = info[clip]
        let long = c.clip.duration
        let len = min(long, clamp(Action.middle(slots.map(\.want)), 1.5, 4))
        let room = max(0, long - len)
        var best: (v: Float, a: Double)?
        for a in stride(from: 0, through: room, by: 0.25).map({ $0 })
            + c.moments.map({ clamp($0.t - len * 0.6, 0, room) })
        {
            let w = c.window(a, a + len)
            let all = w.map(\.score)
            let t = Take(clip: clip, a: a, len: len, speed: 1, seen: 0, person: false, kind: nil)
            var v: Float = Analyzer.mean(all) * 0.7 + (all.max() ?? 0) * 0.3
            if let m = c.moments.filter({ $0.from >= a - 0.05 && $0.to <= a + len + 0.05 }).map(\.power).max() {
                v += 1.3 * m
            }
            v -= 3 * Float(w.filter(\.bad).count) / Float(max(1, w.count))
            if slots.contains(where: { $0.take.overlaps(t) }) { v -= 10 }
            if v > best?.v ?? -.infinity { best = (v, a) }
        }
        return piece(clip, best?.a ?? 0, (best?.a ?? 0) + len)
    }
    /// How long the film is once this much is added.
    private func length(_ more: Double) -> Double {
        ((cuts[slots.count] + more) * Renderer.fps).rounded() / Renderer.fps
    }
    /// Puts a piece of footage into the film as a new shot, exactly as it was cut. The film gets longer.
    mutating func insert(_ t: Take, at j: Int) {
        let i = clamp(j, 0, slots.count)
        let want = t.len / t.speed
        let total = length(want)
        slots.insert(
            Slot(id: (slots.map(\.id).max() ?? 0) + 1, take: t, pinned: true, exact: true, want: want, at: 0), at: i)
        alike.insert(likeness(t), at: i)
        cuts.append(total)
        if let d = drop, i <= d { drop = d + 1 }
        for k in slots.indices where k != i { settle(k) }
        align(total)
    }
    /// Shows exactly this piece of footage in a shot's place. The film gets longer or shorter by the difference.
    mutating func trim(_ i: Int, to t: Take) {
        let want = t.len / t.speed
        let total = length(want - slots[i].want)
        slots[i] = Slot(id: slots[i].id, take: t, pinned: true, exact: true, want: want, at: 0)
        alike[i] = likeness(t)
        for k in slots.indices where k != i { settle(k) }
        align(total)
    }

    /// Moves a shot to another place. Shots keep their length, the music is cut again so that its drop still lands
    /// on the same shot, and the cuts go back onto the beat.
    mutating func move(_ i: Int, to j: Int) {
        guard i != j, slots.indices.contains(i), slots.indices.contains(j) else { return }
        let big = drop.map { slots[$0].id }
        slots.insert(slots.remove(at: i), at: j)
        alike.insert(alike.remove(at: i), at: j)
        drop = big.flatMap { id in slots.firstIndex { $0.id == id } }
        align()
    }
    /// Whether the music has a drop that can be put on a shot.
    var hasDrop: Bool { score.hit != nil }
    /// Cuts the music again so that its drop lands on this shot.
    mutating func land(_ i: Int) {
        guard hasDrop, i != drop else { return }
        drop = i
        align()
    }

    /// Fits music and cuts to the shots as they are now. `length` is given when the film gets longer or shorter.
    private mutating func align(_ length: Double? = nil) {
        let n = slots.count
        let total = length ?? cuts[n]
        let want = slots.map(\.want)
        let room = slots.indices.map(room)
        var pins = [0: 0.0, n: total]
        /// Whether shots cut by hand leave hardly anything on one side of a cut that can give way, so that the music has to.
        func tight(_ d: Int) -> Bool {
            [slots[..<d], slots[d...]].contains { s in
                s.contains(where: \.exact) && s.filter { !$0.exact }.map(\.want).reduce(0, +) < 3
            }
        }
        if let d = drop, hasDrop {
            func at(_ k: Int) -> Double { want[..<k].reduce(0, +) }
            if let s = score.landing(at: at(d), of: total, sharp: tight(d)) {
                score = s
                pins[d] = s.drop
            } else {
                // The track can't be stretched that far. Its drop stays where it is, and goes to the shot nearest to it.
                let from = score.drop < total - 0.5 ? score : score.plain
                // Music that starts with its drop belongs to the first shot; pinning a later one there would leave no time for it.
                let k =
                    from.drop < Self.shortest ? 0 : (1..<n).min { abs(at($0) - from.drop) < abs(at($1) - from.drop) }!
                score = from.lasting(total, drop: k > 0 && tight(k) ? at(k) : nil)
                drop = k
                if k > 0 { pins[k] = score.drop }
            }
        } else if let s = score.landing(at: nil, of: total) {
            score = s
        } else if score.reel != nil, abs(score.length - total) > 0.001 {
            // The shot on the drop is gone. The music still has to end with the film.
            let from = score.drop < total - 1 ? score : score.plain
            score = from.lasting(total, drop: from.drop < total - 1 ? nil : total * 0.6)
        }
        // What is told in a vlog matters more than the beat.
        if s.template == .vlog {
            cuts = want.reduce(into: [0]) { $0.append((($0.last! + $1) * Renderer.fps).rounded() / Renderer.fps) }
        } else {
            cuts = Editor.recut(
                want, least: room.map(\.least), most: room.map(\.most), exact: slots.map(\.exact), beats: score.beats,
                pins: pins)
        }
        for i in 0..<n { refit(i, room[i]) }
    }
    private struct Room { var from: Double, to: Double, least: Double, most: Double, key: Moment? }
    /// How far a shot can be trimmed without losing its moment, and how far it can run on before the footage turns bad
    /// or another shot begins.
    private func room(_ i: Int) -> Room {
        let h = slots[i].home
        let c = info[h.clip]
        let end = h.a + h.len
        if slots[i].exact { return Room(from: h.a, to: end, least: slots[i].want, most: slots[i].want, key: nil) }
        var lo = 0.0
        var hi = max(end, c.clip.duration - 0.05)
        for f in c.frames where f.bad {
            if f.t < h.a { lo = max(lo, f.t + 0.1) } else if f.t > end { hi = min(hi, f.t - 0.1) }
        }
        for (k, x) in slots.enumerated() where k != i && x.home.clip == h.clip {
            if x.home.a >= end {
                hi = min(hi, (x.home.a + end) / 2)
            } else if x.home.a + x.home.len <= h.a {
                lo = max(lo, (x.home.a + x.home.len + h.a) / 2)
            } else {
                lo = h.a
                hi = end
            }
        }
        lo = min(lo, h.a)
        hi = max(hi, end)
        let key = c.moments.filter { $0.from >= h.a - 0.05 && $0.to <= end + 0.05 }.max {
            $0.power * (taste.kinds[$0.kind] ?? 1) < $1.power * (taste.kinds[$1.kind] ?? 1)
        }
        if let x = h.hit {
            return Room(
                from: lo, to: hi,
                least: min(slots[i].want, max(0.5, Bend.film(min(end - x, 0.2)) - Bend.film(max(h.a - x, -0.25)))),
                most: Bend.film(hi - x) - Bend.film(lo - x), key: nil)
        }
        return Room(
            from: lo, to: hi, least: min(slots[i].want, max(0.5, key.map { ($0.to - $0.from) / h.speed + 0.1 } ?? 0)),
            most: (hi - lo) / h.speed, key: key)
    }
    /// Trims or extends a shot to the time it now has, with the moment it shows on a strong beat if there is one.
    private mutating func refit(_ i: Int, _ r: Room) {
        let h = slots[i].home
        let len = cuts[i + 1] - cuts[i]
        let need = len * h.speed
        let there = score.track(cuts[i])
        if slots[i].exact || s.template == .vlog {
            slots[i].take = h
            return
        }
        if let x = h.hit {
            // The moment it slows down for stays about where it was in the shot, or goes on a strong beat close to that.
            if abs(len - h.lasts) < 0.001, score.beats.isEmpty || abs(there - slots[i].at) < 0.02 {
                slots[i].take = h
                alike[i] = likeness(h)
                return
            }
            let f = place(h.film(at: x) / h.lasts * len, cuts[i], len)
            let first = max(0, len - Bend.film(r.to - x))
            let at = clamp(f, first, max(first, min(len, -Bend.film(r.from - x))))
            slots[i].take = take(h, x + Bend.source(-at), Bend.source(len - at) - Bend.source(-at))
            alike[i] = likeness(slots[i].take)
            return
        }
        if abs(need - h.len) < 0.001, score.beats.isEmpty || abs(there - slots[i].at) < 0.02 {
            slots[i].take = h
            alike[i] = likeness(h)
            return
        }
        let t = r.key?.t ?? instant(h)
        let part = clamp((t - h.a) / h.len, 0, 1)
        var lo = r.from
        var hi = max(r.from, r.to - need)
        if let k = r.key, k.to - k.from <= need {
            let a = max(lo, k.to - need)
            let b = min(hi, k.from)
            if a <= b {
                lo = a
                hi = b
            }
        }
        // Close to how it was framed in time before, moved a little to land on a beat.
        let plain = clamp(t - part * need, lo, hi)
        var onBeat: Double?
        if r.key != nil {
            for x in hits(cuts[i], len) {
                let v = t - x * h.speed
                if v < lo || v > hi || abs(v - plain) > 0.6 * h.speed { continue }
                if let o = onBeat, abs(o - plain) <= abs(v - plain) { continue }
                onBeat = v
            }
        }
        slots[i].take = take(h, onBeat ?? plain, need)
        alike[i] = likeness(slots[i].take)
    }
    /// The strong beat closest to a place in a shot, if there is one close by.
    private func place(_ f: Double, _ from: Double, _ len: Double) -> Double {
        hits(from, len).min { abs($0 - f) < abs($1 - f) }.flatMap { abs($0 - f) < 0.6 ? $0 : nil } ?? f
    }

    // MARK: Slowing down

    /// The best instant to slow down for in a take: an arrow that is let go, with something to see before and after it.
    func release(in t: Take) -> Moment? {
        info[t.clip].moments.filter { m in
            m.hit.map { $0 > t.a + 0.2 && $0 < t.a + t.len - 0.15 } ?? false && (m.sure ?? 0) >= Release.enough
        }.max { $0.power + ($0.sure ?? 0) * 0.1 < $1.power + ($1.sure ?? 0) * 0.1 }
    }
    /// The same shot, no longer and with the same thing happening on the same beat, but slowed down for the release.
    private func bent(_ t: Take, _ i: Int) -> Take? {
        let len = cuts[i + 1] - cuts[i]
        guard t.hit == nil, t.speed == 1, len >= 1.6, let m = release(in: t), let x = m.hit else { return nil }
        // Slow motion needs less footage, so there is always enough of it in the take.
        let f = clamp(place(m.t - t.a, cuts[i], len), 0.5, len - 0.85)
        var a = x + Bend.source(-f)
        var b = x + Bend.source(len - f)
        let more = max(t.a - a, 0)
        if more > 0 {
            a += more
            b = x + Bend.source(len + Bend.film(a - x))
        }
        guard b <= t.a + t.len + 0.001 else { return nil }
        return take(
            {
                var h = t
                h.hit = x
                return h
            }(), a, b - a)
    }
    /// The few shots that slow down by themselves: the strongest releases, spread over the film. Too many would be a mannerism.
    private func bends(_ takes: [Take?]) -> [(Int, Take)] {
        guard s.release, s.template.slows else { return [] }
        let n = takes.count
        let most = max(1, Int((cuts[n] / 15).rounded()))
        var out: [(Int, Take)] = []
        let all = (0..<n).compactMap { i -> (Float, Int, Take)? in
            // The shot before the drop ends in black.
            guard !(slots.count == n && slots[i].pinned), i + 1 != drop, let t = takes[i], let b = bent(t, i),
                let m = release(in: t)
            else { return nil }
            return (m.power + 0.1 * (m.sure ?? 0) + (i == drop ? 0.8 : i == n - 1 ? 0.3 : 0), i, b)
        }.sorted { $0.0 > $1.0 }
        for (_, i, t) in all where out.count < most && out.allSatisfy({ abs($0.0 - i) > 2 && $0.1.clip != t.clip }) {
            out.append((i, t))
        }
        return out
    }
    /// Another part of the same piece of footage.
    private func take(_ h: Take, _ a: Double, _ len: Double) -> Take {
        let c = info[h.clip]
        let w = c.window(a, a + len)
        var t = h
        t.a = a
        t.len = len
        if h.hit != nil { t.bend(h.hit) }
        t.seen = (w.startIndex + w.endIndex) / 2
        t.person = w.filter { $0.person != nil }.count * 2 > w.count
        t.kind = c.moments.filter { $0.from >= a - 0.05 && $0.to <= a + len + 0.05 }.max { $0.power < $1.power }?.kind
        return t
    }

    func canSkip(_ c: Int) -> Bool { info.indices.contains { $0 != c && !skipped.contains($0) } }
    /// Leaves a whole clip out and replaces every shot that came from it.
    mutating func skip(_ c: Int) {
        guard canSkip(c) else { return }
        skipped.insert(c)
        // A vlog gets shorter without it, unless hardly anything would be left.
        if s.template == .vlog, slots.filter({ $0.take.clip != c }).count > 2 {
            while let i = slots.lastIndex(where: { $0.take.clip == c }) { remove(i) }
            return
        }
        if s.template == .vlog {
            for i in slots.indices where slots[i].take.clip == c { slots[i].pinned = false }
            replan()
            if !slots.contains(where: { $0.take.clip == c }) { return }
        }
        for i in slots.indices where slots[i].take.clip == c {
            if let t = best(i, slots.map(\.take)) {
                put(t, i)
                slots[i].pinned = false
            }
        }
    }
    mutating func unskip() { skipped = [] }
    /// Whether these choices still make sense with other settings; the look and the files to make don't matter.
    func fits(_ o: Settings) -> Bool { o.alike(s) && o.customMusic == s.customMusic }

    // MARK: Result

    /// The instant that shows best what a take is about.
    func instant(_ t: Take) -> Double {
        let c = info[t.clip]
        let w = c.window(t.a, t.a + t.len)
        let peak = c.moments.filter { $0.t >= t.a && $0.t <= t.a + t.len }.max { $0.power < $1.power }
        func v(_ f: FrameInfo) -> Float {
            f.action + f.score * 0.4 - (f.bad ? 2 : 0)
                + (peak.map { $0.kind != .aim && abs($0.t - f.t) < 0.3 } == true ? 0.6 : 0)
        }
        return clamp(w.max { v($0) < v($1) }?.t ?? t.a, t.a, t.a + t.len)
    }

    func shot(_ t: Take, from: Double, to: Double) -> Shot {
        let w = Array(info[t.clip].window(t.a, t.a + t.len))
        let size = info[t.clip].clip.size
        var (c0, c1) = Editor.path(w)
        if t.kind == .aim, let x = Editor.reach(w, aspect: size.width / size.height, long: to - from >= 2.2) {
            c0.x = x.0
            c1.x = x.1
        }
        let still = w.map(\.motion).reduce(0, +) / Float(w.count) < 0.03
        return Shot(
            clip: t.clip, start: t.a, speed: t.speed, hit: t.hit, from: from, to: to, c0: c0, c1: c1,
            push: still ? 0.05 : 0, blackLead: 0)
    }
    func shot(_ i: Int) -> Shot {
        var x = shot(slots[i].take, from: cuts[i], to: cuts[i + 1])
        // A breath of black before the drop.
        if s.template == .epic, let d = drop, d > 0, i == d - 1 { x.blackLead = 0.27 }
        return x
    }
    var shots: [Shot] {
        var out = slots.indices.map(shot)
        // Where one shot runs on into the next, the picture must not jump: the frame moves on from where it was.
        for i in out.indices.dropFirst() where out[i].follows(out[i - 1]) {
            let a = out[i - 1].c1
            let b = out[i].c0
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            out[i - 1].c1 = m
            out[i].c0 = m
            out[i - 1].push = 0
            out[i].push = 0
        }
        return out
    }
}
