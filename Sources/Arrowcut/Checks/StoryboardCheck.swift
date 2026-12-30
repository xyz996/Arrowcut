import AVFoundation
import AppKit

func show(_ b: Board, _ name: String) {
    for (k, x) in b.shots.enumerated() {
        print(
            "\(name)|\(k)|\(b.info[x.clip].clip.url.lastPathComponent)|\(String(format: "%.3f|%.3f|%.2f|%.3f", x.start, x.length * x.speed, x.speed, x.length))|\(k == b.drop ? "drop" : "")"
        )
    }
}
/// Makes every kind of decision on a film and returns how many rules were broken.
/// A film of one or two shots, as short lengths give, has next to nothing to decide on.
func decide(_ first: Board) -> Int {
    guard first.slots.count > 2 else { return 0 }
    let name = first.s.template.rawValue
    var fails = 0
    func rule(_ ok: Bool, _ what: String) {
        if !ok {
            fails += 1
            print("# BROKEN \(name): \(what)")
        }
    }
    func badness(_ b: Board, _ t: Take) -> Int { b.info[t.clip].window(t.a, t.a + t.len).filter(\.bad).count }
    func sound(_ b: Board, _ what: String, scarce: Bool = false, shorter: Bool = false) {
        rule(
            b.cuts.count == b.slots.count + 1 && zip(b.cuts, b.cuts.dropFirst()).allSatisfy { $0 < $1 },
            what + ": cuts out of order")
        rule(
            b.cuts.first == 0 && (b.cuts.last == first.cuts.last || shorter && b.cuts.last! < first.cuts.last!),
            what + ": length changed")
        rule(
            b.score.reel == nil || abs(b.score.length - b.cuts.last!) < 0.04,
            what + ": the music lasts \(b.score.length) s and the film \(b.cuts.last!) s")
        for i in b.slots.indices {
            let t = b.slots[i].take
            let x = b.shot(i)
            rule(abs(t.len - x.length * t.speed) < 0.001, what + ": shot \(i + 1) doesn't fill its gap")
            rule(
                t.a >= 0 && t.a + t.len <= b.info[t.clip].clip.duration + 0.05,
                what + ": shot \(i + 1) runs past its clip")
            for j in 0..<i where !scarce && b.slots[j].take.overlaps(t) {
                rule(false, what + ": shots \(j + 1) and \(i + 1) show the same moment")
            }
        }
        rule(Set(b.slots.map(\.id)).count == b.slots.count, what + ": two shots share an id")
    }
    func same(_ a: Board, _ b: Board, but i: Int?, _ what: String) {
        for k in a.slots.indices where k != i { rule(a.slots[k] == b.slots[k], what + ": shot \(k + 1) changed too") }
    }
    sound(first, "first cut")
    let n = first.slots.count
    // With little footage a film may get shorter when a shot is taken out: there is nothing to fill the gap with.
    let scarce = first.long || first.info.map(\.clip.duration).reduce(0, +) < 8 * first.cuts.last!
    var spent: [Double] = []
    var offered: [Int] = []
    for i in 0..<n {
        let t0 = Date()
        let o = first.options(for: i)
        spent.append(Date().timeIntervalSince(t0))
        offered.append(o.count)
        for (k, t) in o.enumerated() {
            rule(badness(first, t) == 0, "option \(k + 1) for shot \(i + 1) is bad footage")
            rule(
                !first.slots.contains { $0.take.overlaps(t) },
                "option \(k + 1) for shot \(i + 1) is in the film already")
            rule(!o.prefix(k).contains { $0.overlaps(t) }, "option \(k + 1) for shot \(i + 1) is offered twice")
            if k < 4 {
                let x = first.shot(t, from: first.cuts[i], to: first.cuts[i + 1])
                print(
                    "offer-\(name)|\(i)|\(first.info[t.clip].clip.url.lastPathComponent)|\(String(format: "%.3f|%.3f|%.2f|%.3f", x.start, x.length * x.speed, x.speed, x.length))|\(i == first.drop ? "drop" : "")"
                )
            }
        }
        var b = first
        var was: [Take] = []
        for _ in 0..<4 {
            was.append(b.slots[i].take)
            let count = b.options(for: i, most: 1).count
            b.swap(i)
            if count > 0 {
                rule(
                    !was.contains { $0.overlaps(b.slots[i].take) }, "swap brought back a refused take in shot \(i + 1)")
            }
        }
        same(first, b, but: i, "swap")
        sound(b, "swap")
        if let t = o.last {
            b = first
            b.use(t, in: i)
            rule(b.slots[i].take == t && b.slots[i].pinned, "a chosen take wasn't kept")
            same(first, b, but: i, "use")
            sound(b, "use")
        }
        // Take shots out one after another until three are left.
        b = first
        let grew = b.remove(i)
        sound(b, "remove \(i + 1)", shorter: scarce)
        rule(b.slots.count == (n > 3 ? n - 1 : n), "remove didn't")
        // Where no shot beside it can go on for longer, a long film gets shorter, and its music with it.
        let cut = b.cuts.last! < first.cuts.last! - 0.001
        if cut {
            rule(
                b.slots.map(\.id) == first.slots.enumerated().filter { $0.offset != i }.map(\.element.id),
                "remove \(i + 1) changed the order")
        } else {
            for k in b.slots.indices where k != grew {
                rule(first.slots.contains(b.slots[k]), "remove \(i + 1) changed another shot")
            }
        }
        if let d = first.drop, cut {
            rule(
                i == d || b.drop.map { b.slots[$0].id } == first.slots[d].id,
                "remove \(i + 1): the drop went to another shot")
        } else if let d = first.drop, i != 0 || d != 1 {
            rule(b.drop.map { b.cuts[$0] } == first.cuts[d], "remove \(i + 1) lost the drop")
        }
        if n > 40, i % 8 != 0 { continue }  // in a long film every eighth shot is enough for this
        while b.slots.count > max(3, n / 2) {
            b.remove(i % b.slots.count)
            sound(b, "remove half", shorter: scarce)
        }
        while b.canRemove { b.remove(0) }
        rule(b.slots.count == min(3, n), "stopped removing at \(b.slots.count)")
    }
    var b = first
    for i in stride(from: 1, to: n, by: 4) { b.pin(i) }
    let kept = b.slots.filter(\.pinned)
    for v in 1...3 {
        let before = b
        let t0 = Date()
        b.another()
        sound(b, "version \(v)")
        show(b, "another\(v)-\(name)")
        for k in kept { rule(b.slots.contains(k), "version \(v) changed a pinned shot") }
        let moved = zip(before.slots, b.slots).filter { !$0.0.pinned && !$0.0.take.overlaps($0.1.take) }.count
        print(
            "# \(name) version \(v): \(moved) of \(n - kept.count) unpinned shots new,",
            b.slots.filter { badness(b, $0.take) > 0 }.count, "with bad footage,",
            String(format: "%.2fs", Date().timeIntervalSince(t0)))
    }
    b = first
    let clip = b.slots[0].take.clip
    b.skip(clip)
    sound(b, "skip", scarce: scarce)
    rule(!b.slots.contains { $0.take.clip == clip }, "a skipped clip is still used")
    for c in b.info.indices { b.skip(c) }
    sound(b, "skip all", scarce: true)
    rule(b.skipped.count == b.info.count - 1, "every clip was skipped")
    rearrange(first, rule) { sound($0, $1, shorter: scarce) }
    byHand(first, rule)
    keeping(first, rule)
    print(
        "# \(name): \(n) shots, options each \(offered.min()!)-\(offered.max()!),",
        String(format: "slowest %.2fs, usual %.2fs", spent.max()!, Action.middle(spent)),
        fails == 0 ? "all rules kept" : "\(fails) BROKEN")
    return fails
}
/// Moves shots around and checks that the film, the footage and the music still fit together.
func rearrange(_ first: Board, _ rule: (Bool, String) -> Void, _ sound: (Board, String) -> Void) {
    let name = first.s.template.rawValue
    let n = first.slots.count
    let big = first.drop.map { first.slots[$0].id }
    var seed: UInt64 = 7
    func dice(_ k: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(k))
    }
    var bends: [Double] = []
    var took: [Double] = []
    var onBeat = (0, 0)
    var jumps: [Double] = []
    var recut = 0
    var moves = 0
    var lost = 0
    func key(_ b: Board, _ t: Take) -> Moment? {
        b.info[t.clip].moments.filter { $0.from >= t.a - 0.05 && $0.to <= t.a + t.len + 0.05 }.max {
            $0.power < $1.power
        }
    }
    /// Share of cuts that fall on a hit found by listening to the finished music, without knowing how it was cut.
    func beat(_ b: Board) -> (Int, Int) {
        guard b.score.reel != nil else { return (0, 0) }
        let p = b.score.pcm()
        let hits = Music.beats(p)
        let inner = b.cuts.dropFirst().dropLast()
        rule(abs(p.seconds - b.cuts.last!) < 0.04, "the music is \(p.seconds) s long and the film \(b.cuts.last!) s")
        if let d = b.drop, b.cuts[d] > 1 {
            jumps.append(
                Double(p.rms(b.cuts[d], b.cuts[d] + 1.2) / max(0.004, p.rms(b.cuts[d] - 1.0, b.cuts[d] - 0.05))))
        }
        return (inner.filter { c in hits.contains { abs($0.t - c) < 0.045 } }.count, inner.count)
    }
    func check(_ b: Board, _ what: String) {
        sound(b, what)
        moves += 1
        if b.score.parts != first.score.parts { recut += 1 }
        for (i, x) in b.slots.enumerated() {
            let len = b.cuts[i + 1] - b.cuts[i]
            bends.append(abs(len - x.want) / x.want)
            let bad = { (t: Take) in b.info[t.clip].window(t.a, t.a + t.len).filter(\.bad).count }
            rule(bad(x.take) <= bad(x.home), what + ": shot \(i + 1) ran on into bad footage")
            rule(x.take.overlaps(x.home), what + ": shot \(i + 1) shows something else now")
            if let k = key(b, x.home), !(k.from >= x.take.a - 0.06 && k.to <= x.take.a + x.take.len + 0.06) {
                lost += 1
            }
        }
        if let d = b.drop, b.hasDrop {
            rule(abs(b.cuts[d] - b.score.drop) < 0.018, what + ": the drop is off by \(b.cuts[d] - b.score.drop)")
        }
        let q = beat(b)
        onBeat.0 += q.0
        onBeat.1 += q.1
    }
    let start = beat(first)
    jumps = []
    var pairs: [(Int, Int)] = [(0, n - 1), (n - 1, 0), (0, 1), (1, 0)]
    if let d = first.drop {
        pairs += [(d, 0), (d, n - 1), (d, max(0, d - 2)), (d, min(n - 1, d + 2)), (0, d), (n - 1, d)]
    }
    while pairs.count < 26 { pairs.append((dice(n), dice(n))) }
    for (i, j) in pairs where i != j {
        var b = first
        let t0 = Date()
        b.move(i, to: j)
        took.append(Date().timeIntervalSince(t0))
        var ids = first.slots.map(\.id)
        ids.insert(ids.remove(at: i), at: j)
        let what = "move \(i + 1) to \(j + 1)"
        rule(b.slots.map(\.id) == ids, what + ": wrong order")
        check(b, what)
        if let big {
            // In a very short film the music can't always be cut so that its drop follows the shot.
            let before = ids.prefix { $0 != big }.compactMap { id in first.slots.first { $0.id == id }?.want }
            guard first.score.landing(at: before.reduce(0, +), of: first.cuts.last!) != nil else { continue }
            rule(b.drop.map { b.slots[$0].id } == big, what + ": the drop went to another shot")
        }
        b.move(j, to: i)
        rule(
            b.slots == first.slots && b.cuts == first.cuts && b.score.parts == first.score.parts
                && b.drop == first.drop, what + " and back isn't the same film")
    }
    // Many moves in a row, mixed with everything else.
    var b = first
    b.pin(min(2, n - 1))
    let pinned = b.slots[min(2, n - 1)].id
    var given = false  // the pinned shot was swapped or taken out on purpose
    for k in 0..<12 {
        let i = dice(b.slots.count)
        let j = dice(b.slots.count)
        b.move(i, to: j)
        check(b, "move \(k + 1) of many")
        if k == 3 {
            let i = dice(b.slots.count)
            given = given || b.slots[i].id == pinned
            b.swap(i)
            sound(b, "swap after moves")
        }
        if k == 5 {
            let i = dice(b.slots.count)
            given = given || b.slots[i].id == pinned
            b.remove(i)
            sound(b, "remove after moves")
        }
        if k == 7 {
            b.another()
            sound(b, "new version after moves")
            rule(given || b.slots.contains { $0.id == pinned && $0.pinned }, "a pinned shot was lost")
        }
        if k == 9, b.hasDrop {
            let i = dice(b.slots.count)
            let id = b.slots[i].id
            let can = b.score.landing(at: b.slots[..<i].map(\.want).reduce(0, +), of: b.cuts.last!) != nil
            b.land(i)
            check(b, "drop on \(i + 1)")
            rule(
                !can || b.drop.map { b.slots[$0].id } == id,
                "the drop didn't land on shot \(i + 1) at \(b.cuts[i]) of \(b.cuts.last!), it is on \((b.drop ?? -1) + 1) at \(b.score.drop), hit \(b.score.hit ?? -1), songs \(b.score.reel!.spots.map { Double($0.to - $0.from) / PCM.rate })"
            )
        }
        if k == 10, let t = b.options(for: 1).last {
            b.use(t, in: 1)
            sound(b, "use after moves")
        }
    }
    show(b, "moved-\(name)")
    bends.sort()
    took.sort()
    jumps.sort()
    print(
        "# \(name) moving: \(moves) films, music cut again in \(recut), \(lost) of \(bends.count) shots lost part of their moment;",
        String(
            format: "length change usual %.0f%%, 95%% under %.0f%%, most %.0f%%; %.2fs at most",
            Action.middle(bends) * 100, bends[bends.count * 95 / 100] * 100, bends.last! * 100, took.last!))
    if start.1 > 0 {
        print(
            "# \(name) beat: \(start.0 * 100 / start.1)% of cuts on a hit at first, \(onBeat.0 * 100 / max(1, onBeat.1))% after moving;",
            jumps.isEmpty
                ? "no drop"
                : String(
                    format: "music gets %.1f times louder at the drop, at least %.1f", Action.middle(jumps), jumps[0]))
    }
}
/// Adds pieces from the library and cuts shots from-to by hand, and checks that they are shown exactly like that.
func byHand(_ first: Board, _ rule: (Bool, String) -> Void) {
    let name = first.s.template.rawValue
    var seed: UInt64 = 11
    func dice(_ k: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(k))
    }
    func some(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(dice(1000)) / 1000 }
    var films = 0
    var onBeat = (0, 0)
    var kept = 0
    var landed = 0
    var took: [Double] = []
    var squeeze: [Double] = []
    var longest = 0.0
    var shortest = 1e9
    func check(_ b: Board, _ long: Double, _ hand: [Int: Take], _ what: String) {
        films += 1
        let end = b.cuts[b.slots.count]
        longest = max(longest, end)
        shortest = min(shortest, end)
        rule(
            b.cuts.count == b.slots.count + 1 && b.cuts[0] == 0
                && zip(b.cuts, b.cuts.dropFirst()).allSatisfy { $1 - $0 > 0.15 }, what + ": cuts out of order \(b.cuts)"
        )
        rule(abs(end - long) < 0.001, what + ": the film lasts \(end) s instead of \(long)")
        rule(Set(b.slots.map(\.id)).count == b.slots.count, what + ": two shots share an id")
        for (i, x) in b.slots.enumerated() {
            let shot = b.shot(i)
            let t = x.take
            rule(abs(t.len - shot.length * t.speed) < 0.001, what + ": shot \(i + 1) doesn't fill its gap")
            rule(
                t.a >= 0 && t.a + t.len <= b.info[t.clip].clip.duration + (x.exact ? 0.001 : 0.05),
                what
                    + ": shot \(i + 1) runs past its clip, \(t.a) + \(t.len) of \(b.info[t.clip].clip.duration), wants \(x.want), drop on \((b.drop ?? -1) + 1) at \(b.score.drop), \(b.slots.prefix(4).map(\.exact))"
            )
            if let h = hand[x.id] {
                rule(
                    t.clip == h.clip && t.a == h.a && abs(t.len - h.len) < 0.001 && t.speed == h.speed && x.pinned
                        && x.exact, what + ": shot \(i + 1) isn't exactly as it was cut")
            } else {
                squeeze.append(abs(shot.length - x.want) / x.want)
            }
        }
        rule(hand.keys.allSatisfy { k in b.slots.contains { $0.id == k } }, what + ": a shot cut by hand is gone")
        guard b.score.reel != nil else { return }
        if films % 5 == 1 {
            let p = b.score.pcm()
            rule(abs(p.seconds - end) < 0.04, what + ": the music is \(p.seconds) s long and the film \(end) s")
        }
        rule(
            b.score.parts.allSatisfy { $0.length > 0 && $0.to <= b.score.reel!.end + 0.01 },
            what + ": the music has an empty piece \(b.score.parts)")
        if let d = b.drop, b.hasDrop {
            rule(abs(b.cuts[d] - b.score.drop) < 0.018, what + ": the drop is off by \(b.cuts[d] - b.score.drop)")
        }
        let hits = b.score.beats
        let free = b.cuts.indices.dropFirst().dropLast().filter { !b.slots[$0 - 1].exact || !b.slots[$0].exact }
        onBeat.0 += free.filter { c in hits.contains { abs($0.t - b.cuts[c]) < 0.03 } }.count
        onBeat.1 += free.count
    }
    func close(_ a: Board, _ b: Board) -> Bool {
        a.slots.map(\.id) == b.slots.map(\.id) && zip(a.cuts, b.cuts).allSatisfy { abs($0 - $1) < 0.001 }
            && a.drop == b.drop
            && zip(a.slots, b.slots).allSatisfy { $0.take.clip == $1.take.clip && abs($0.take.a - $1.take.a) < 0.001 }
    }
    let n = first.slots.count
    let long = first.cuts[n]
    let big = first.drop.map { first.slots[$0].id }
    // What the library offers to begin with.
    for c in first.info.indices {
        let t = first.suggest(c)
        let w = first.info[c].window(t.a, t.a + t.len)
        let used = first.slots.contains { $0.take.overlaps(t) }
        print(
            "library-\(name)|\(c)|\(first.info[c].clip.url.lastPathComponent)|\(String(format: "%.3f|%.3f|%.2f|%.3f", t.a, t.len, t.speed, t.len / t.speed))|\(t.kind?.rawValue ?? "-") bad \(w.filter(\.bad).count) of \(w.count)\(used ? " USED" : "")"
        )
    }
    // One piece at a time, in every place, and out again.
    for j in 0...n {
        let c = dice(first.info.count)
        let t = first.suggest(c)
        let x = t.len / t.speed
        var b = first
        let t0 = Date()
        b.insert(t, at: j)
        took.append(Date().timeIntervalSince(t0))
        let what = "add at \(j + 1)"
        let id = b.slots[j].id
        check(b, long + x, [id: t], what)
        rule(b.slots[j].take == t, what + ": went elsewhere")
        rule(b.slots.filter { $0.id != id }.map(\.id) == first.slots.map(\.id), what + ": the others changed places")
        if let big {
            landed += 1
            if b.drop.map({ b.slots[$0].id }) == big { kept += 1 }
        }
        let at = b.remove(j)
        rule(at < b.slots.count, what + ": nothing selected")
        rule(close(b, first), what + " and out again isn't the same film")
    }
    // Every shot made shorter and longer.
    for i in 0..<n {
        for k in 0..<3 {
            let h = first.slots[i].take
            let dur = first.info[h.clip].clip.duration
            var b = first
            let t =
                k == 0
                ? b.piece(h.clip, h.a, h.a + h.len * 0.45, speed: h.speed)
                : k == 1
                    ? b.piece(h.clip, max(0, h.a - 1.3), h.a + h.len + 0.9, speed: h.speed)
                    : b.piece(h.clip, some(0, dur - 1), some(0.5, dur))
            let t0 = Date()
            b.trim(i, to: t)
            took.append(Date().timeIntervalSince(t0))
            check(b, long + t.len / t.speed - first.slots[i].want, [b.slots[i].id: t], "cut \(k) of shot \(i + 1)")
            if let big {
                landed += 1
                if b.drop.map({ b.slots[$0].id }) == big { kept += 1 }
            }
            b.trim(i, to: h)
            rule(b.slots[i].take.a == h.a && abs(b.cuts[n] - long) < 0.001, "shot \(i + 1) can't be cut back")
        }
    }
    // Whole films: many decisions in a row, up to everything cut by hand.
    for round in 0..<4 {
        var b = first
        var hand: [Int: Take] = [:]
        var total = long
        func add(_ t: Take, _ j: Int) {
            b.insert(t, at: j)
            hand[b.slots[j].id] = t
            total += t.len / t.speed
        }
        func take(_ i: Int) {
            let x = b.slots[i]
            let was = b.cuts[b.slots.count]
            b.remove(i)
            hand[x.id] = nil
            if x.exact || b.cuts[b.slots.count] < was - 0.001 { total -= x.want }
        }
        func cut(_ i: Int, _ t: Take) {
            total += t.len / t.speed - b.slots[i].want
            b.trim(i, to: t)
            hand[b.slots[i].id] = t
        }
        for k in 0..<14 {
            let i = dice(b.slots.count)
            let what = "round \(round + 1), step \(k + 1)"
            switch k % 7 {
            case 0, 3: add(b.suggest(dice(b.info.count)), i)
            case 1, 4:
                let h = b.slots[i].take
                let d = b.info[h.clip].clip.duration
                let a = some(0, max(0.1, d - 1))
                cut(i, b.piece(h.clip, a, a + some(0.3, 6), speed: b.speeds(h.clip)[dice(b.speeds(h.clip).count)]))
            case 2: b.move(i, to: dice(b.slots.count))
            case 5: if b.slots.count > 4 { take(i) }
            default:
                if b.hasDrop {
                    b.land(i)
                    rule(b.drop.map { b.cuts[$0] >= 0 } == true, what + ": no drop")
                } else {
                    b.another()
                }
            }
            check(b, total, hand, what)
        }
        b.another()
        check(b, total, hand, "round \(round + 1), another version")
        if round == 0 {
            for i in b.slots.indices where !b.slots[i].exact {
                let h = b.slots[i].take
                cut(i, b.piece(h.clip, h.a, h.a + h.len, speed: h.speed))
                check(b, total, hand, "all by hand, shot \(i + 1)")
            }
        }
        if round == 1 {
            while b.canRemove {
                take(0)
                check(b, total, hand, "down to \(b.slots.count)")
            }
            for i in b.slots.indices {
                cut(i, b.piece(0, Double(i), Double(i)))
                check(b, total, hand, "as short as it gets")
            }
        }
        if round == 2 {
            for c in b.info.indices.prefix(8) {
                add(b.piece(c, 0, 1e3), b.slots.count)
                check(b, total, hand, "whole clip \(c + 1)")
            }
        }
        if round == 3 { show(b, "hand-\(name)") }
    }
    took.sort()
    squeeze.sort()
    print(
        "# \(name) by hand: \(films) films from \(String(format: "%.1f to %.0f s", shortest, longest)), cut exactly from-to;",
        big == nil ? "no drop;" : "the drop kept its shot in \(kept) of \(landed);",
        onBeat.1 > 0 && onBeat.0 > 0 ? "\(onBeat.0 * 100 / onBeat.1)% of the other cuts on a beat;" : "",
        String(
            format: "other shots changed by %.0f%% usually, 95%% under %.0f%%; %.2fs at most",
            Action.middle(squeeze) * 100, squeeze[squeeze.count * 95 / 100] * 100, took.last!))
}

/// Checks a vlog: in the order it was filmed, nothing twice, nothing bad, nobody cut off, and changed the way a person expects.
func vlogRules(_ first: Board) -> Int {
    var fails = 0
    var films = 0
    var took = 0.0
    var cutOff = 0
    var ends = 0
    func rule(_ ok: Bool, _ what: String) {
        if !ok {
            fails += 1
            print("# BROKEN vlog \(timecode(first.cuts.last!)): \(what)")
        }
    }
    var seed: UInt64 = 5
    func dice(_ k: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(k))
    }
    let info = first.info
    let place = Dictionary(uniqueKeysWithValues: Vlog.order(info).enumerated().map { ($1, $0) })
    func check(_ b: Board, _ what: String, order: Bool = true, edited: Bool = false) {
        films += 1
        let end = b.cuts.last!
        rule(
            b.cuts.count == b.slots.count + 1 && b.cuts[0] == 0
                && zip(b.cuts, b.cuts.dropFirst()).allSatisfy { $0 < $1 }, what + ": cuts out of order")
        rule(Set(b.slots.map(\.id)).count == b.slots.count, what + ": two shots share an id")
        rule(
            abs(b.slots.map(\.want).reduce(0, +) - end) < 0.03 * Double(b.slots.count),
            what + ": the shots don't add up to the film")
        if b.score.reel != nil {
            let long = b.score.parts.map(\.length).reduce(0, +)
            rule(
                long > end - 1.2 && b.score.parts.allSatisfy { $0.length > 0 && $0.to <= b.score.reel!.end + 0.01 },
                what + ": the music is \(long) s long and the film \(end) s")
            rule(b.score.slice(max(0, end - 20), end).count > 0, what + ": no music at the end")
        }
        for (i, x) in b.slots.enumerated() {
            let t = x.take
            let shot = b.shot(i)
            rule(
                abs(t.len - shot.length * t.speed) < 0.035,
                what + ": shot \(i + 1) doesn't fill its gap, \(t.len) and \(shot.length)")
            rule(
                t.a >= 0 && t.a + t.len <= info[t.clip].clip.duration + 0.05,
                what + ": shot \(i + 1) runs past its clip")
            if edited { continue }
            rule(
                info[t.clip].window(t.a + 0.1, t.a + t.len - 0.1).allSatisfy { !$0.bad },
                what + ": shot \(i + 1) shows something bad")
            let joined = i > 0 && shot.follows(b.shot(i - 1)) || i + 1 < b.slots.count && b.shot(i + 1).follows(shot)
            rule(x.pinned || joined || t.len >= 2.2, what + ": shot \(i + 1) lasts only \(t.len) s")
            if i > 0, order {
                let o = b.slots[i - 1].take
                rule(
                    (place[o.clip]!, o.a + o.len) <= (place[t.clip]!, t.a + 0.001),
                    what + ": shot \(i + 1) comes before the one before it")
            }
            for y in b.slots[..<i] where y.take.overlaps(t, by: -0.01) {
                rule(false, what + ": shot \(i + 1) shows a moment again")
            }
            // A cut in the middle of what somebody says is only right where the picture turns bad.
            for (e, on) in [
                (t.a, i > 0 && shot.follows(b.shot(i - 1))),
                (t.a + t.len, i + 1 < b.slots.count && b.shot(i + 1).follows(shot)),
            ] where !on {
                ends += 1
                for p in info[t.clip].talk ?? [] where e > p.from + 0.1 && e < p.to - 0.1 {
                    let near = info[t.clip].window(e - 0.6, e + 0.6)
                    if near.allSatisfy({ !$0.bad }), e > 1, e < info[t.clip].clip.duration - 1.2,
                        !b.slots.contains(where: {
                            $0.id != x.id && ($0.take.a == e || abs($0.take.a + $0.take.len - e) < 0.3)
                                && $0.take.clip == t.clip
                        })
                    {
                        cutOff += 1
                    }
                }
            }
        }
        // Where one shot goes straight on from another, the frame must not jump.
        let s = b.shots
        for i in s.indices.dropFirst() where s[i].follows(s[i - 1]) {
            rule(s[i].c0 == s[i - 1].c1 && s[i].push == 0, what + ": the picture jumps at shot \(i + 1)")
        }
    }
    check(first, "first cut")
    rule(cutOff == 0, "\(cutOff) of \(ends) cuts are in the middle of what somebody says")
    let n = first.slots.count
    let long = first.cuts.last!
    for _ in 0..<12 {
        let i = dice(n)
        var b = first
        var t0 = Date()
        b.remove(i)
        took = max(took, Date().timeIntervalSince(t0))
        if n > 3 {
            rule(
                abs(long - first.slots[i].want - b.cuts.last!) < 0.02
                    && b.slots.map(\.take) == first.slots.enumerated().filter { $0.offset != i }.map(\.element.take),
                "remove \(i + 1) did something else")
        }
        check(b, "remove \(i + 1)")
        b = first
        if let o = b.options(for: i, most: 1).first {
            t0 = Date()
            b.swap(i)
            took = max(took, Date().timeIntervalSince(t0))
            rule(b.slots[i].take == o && b.cuts == first.cuts, "swap \(i + 1) did something else")
            check(b, "swap \(i + 1)", order: false)
        }
        b = first
        let j = dice(n)
        t0 = Date()
        b.move(i, to: j)
        took = max(took, Date().timeIntervalSince(t0))
        check(b, "move \(i + 1) to \(j + 1)", order: false)
        rule(abs(b.cuts.last! - long) < 0.02, "moving changed the length")
        b.move(j, to: i)
        rule(
            b.slots == first.slots && zip(b.cuts, first.cuts).allSatisfy { abs($0 - $1) < 0.001 },
            "move \(i + 1) to \(j + 1) and back isn't the same film")
        b = first
        let t = b.suggest(dice(info.count))
        b.insert(t, at: j)
        rule(b.slots[j].take == t && abs(b.cuts.last! - long - t.len / t.speed) < 0.04, "adding did something else")
        check(b, "add", edited: true)
        let h = b.slots[i].take
        let cut = b.piece(h.clip, h.a + 0.5, h.a + h.len * 0.8, speed: h.speed)
        b.trim(i, to: cut)
        rule(b.slots[i].take == cut, "cutting did something else")
        check(b, "cut", edited: true)
    }
    var b = first
    for i in stride(from: 1, to: n, by: 4) { b.pin(i) }
    let kept = b.slots.filter(\.pinned)
    for v in 1...3 {
        let was = b
        let t0 = Date()
        b.another()
        took = max(took, Date().timeIntervalSince(t0))
        check(b, "version \(v)")
        for k in kept { rule(b.slots.contains(k), "version \(v) changed a pinned shot") }
        rule(abs(b.cuts.last! - long) < max(3, long * 0.06), "version \(v) lasts \(b.cuts.last!) s instead of \(long)")
        print(
            "# vlog version \(v): \(b.slots.filter { x in !was.slots.contains { $0.take.overlaps(x.take) } }.count) of \(b.slots.count) shots new, \(timecode(b.cuts.last!))"
        )
    }
    b = first
    let c = b.slots[0].take.clip
    if b.canSkip(c) {
        b.skip(c)
        check(b, "skip")
        rule(!b.slots.contains { $0.take.clip == c }, "a skipped clip is still used")
    }
    if n < 60 {
        keeping(first, rule)
    } else {
        rule(reread(first)?.state == first.state, "it is different after saving")
    }
    print(
        "# vlog \(timecode(long)): \(n) shots, \(films) films checked, \(ends) ends, \(info.compactMap(\.talk).flatMap { $0 }.count) times somebody speaks,",
        String(format: "slowest change %.2f s,", took), fails == 0 ? "all rules kept" : "\(fails) BROKEN")
    return fails
}

/// One picture of a whole storyboard: a frame from the middle of every shot, with its clip and its length.
func sheet(_ b: Board, _ url: URL) async throws {
    let cols = 12
    let w = 160
    let h = 90
    let rows = (b.slots.count + cols - 1) / cols
    let c = CGContext(
        data: nil, width: cols * w, height: rows * (h + 14), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(.black)
    c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
    let made = await withTaskGroup(of: (Int, CGImage?).self) { g in
        for (i, x) in b.slots.enumerated() {
            g.addTask {
                (i, try? await Analyzer.frame(AVURLAsset(url: b.info[x.take.clip].clip.url), b.instant(x.take), 200))
            }
        }
        var out: [Int: CGImage] = [:]
        for await (i, im) in g { out[i] = im }
        return out
    }
    for (i, x) in b.slots.enumerated() {
        let r = CGRect(x: i % cols * w, y: (rows - 1 - i / cols) * (h + 14) + 14, width: w - 2, height: h)
        if let im = made[i] {
            c.saveGState()
            c.clip(to: r)
            let k = max(r.width / Double(im.width), r.height / Double(im.height))
            c.draw(
                im,
                in: CGRect(
                    x: r.midX - Double(im.width) * k / 2, y: r.midY - Double(im.height) * k / 2,
                    width: Double(im.width) * k, height: Double(im.height) * k))
            c.restoreGState()
        }
        c.textPosition = CGPoint(x: r.minX + 2, y: r.minY - 11)
        CTLineDraw(
            CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: String(format: "%d  clip %d  %@  %.1f s", i + 1, x.take.clip, clock(x.take.a), x.want),
                    attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.white])), c)
    }
    if let im = c.makeImage() { Analyzer.writeJPEG(im, url) }
}

/// Random numbers that are the same every time.
struct Seed: RandomNumberGenerator {
    var s: UInt64
    init(_ s: UInt64) { self.s = s }
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
