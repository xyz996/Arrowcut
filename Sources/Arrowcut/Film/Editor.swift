import Foundation

/// Chooses cut points on the music and frames each shot. `Board` decides what goes in between.
enum Editor {
    static func cuts(_ s: Settings, beats: [Beat], total: Double) -> [Double] {
        var c = [0.0]
        var t = 0.0
        let calm = Template.calm(total)
        while true {
            let w = s.template.pace(t / total) * calm
            if total - t < w * 1.6 { break }
            let near = beats.filter { $0.t > t + w * 0.68 && $0.t < t + w * 1.4 && total - $0.t > 1.6 }
            t = near.max { v($0) < v($1) }?.t ?? t + w
            c.append((t * Renderer.fps).rounded() / Renderer.fps)
            func v(_ b: Beat) -> Double { Double(b.s) * (1 - 0.5 * abs(b.t - t - w) / w) }
        }
        return c + [total]
    }

    /// New cut points for shots that already have a length they would like: close to it, on beats, never longer than
    /// their footage lasts. `pins` are cuts with a fixed time: the start, the end and the drop. Shots that were cut by
    /// hand are `exact`: they keep their length to the frame, and the others make room.
    static func recut(
        _ want: [Double], least: [Double], most: [Double], exact: [Bool], beats: [Beat], pins: [Int: Double]
    ) -> [Double] {
        func frame(_ t: Double) -> Double { (t * Renderer.fps).rounded() / Renderer.fps }
        func strain(_ j: Int, _ len: Double) -> Double {
            if exact[j] { return abs(len - want[j]) < 0.5 / Renderer.fps ? 0 : 5000 + 1000 * abs(len - want[j]) }
            guard len > 0.2 else { return 1000 + 1000 * (0.2 - len) }
            let r = abs(len - want[j]) / want[j]
            var c = 6 * r * r + r
            if len < least[j] - 0.02 { c += 2 + 8 * (least[j] - len) / want[j] }
            if len > most[j] + 0.001 { c += 40 + 40 * (len - most[j]) / want[j] }
            return c
        }
        var cuts = [Double](repeating: 0, count: want.count + 1)
        let fixed = pins.keys.sorted()
        for k in fixed { cuts[k] = k == 0 || k == want.count ? pins[k]! : frame(pins[k]!) }
        for (p, q) in zip(fixed, fixed.dropFirst()) where q > p + 1 {
            // What the exact shots leave is shared out among the others.
            let held = (p..<q).filter { exact[$0] }.map { want[$0] }.reduce(0, +)
            let free = (p..<q).filter { !exact[$0] }.map { want[$0] }.reduce(0, +)
            let k = free > 0 ? max(0.1, (cuts[q] - cuts[p] - held) / free) : 1
            var at = cuts[p]
            var rows: [[(t: Double, c: Double, from: Int)]] = [[(cuts[p], 0, 0)]]
            for j in p..<q {
                at += exact[j] ? want[j] : want[j] * k
                var here: [(Double, Double)] = [(cuts[q], 0)]
                if j < q - 1 {
                    let reach = max(0.5, 0.4 * min(want[j], want[j + 1]))
                    here =
                        [(frame(at), beats.isEmpty ? 0 : 0.6)]
                        + beats.filter { abs($0.t - at) < reach }.map { (frame($0.t), 0.5 * (1 - Double($0.s))) }
                    // Where an exact shot has to end or begin, given the cuts on either side of it.
                    func fit(_ t: Double) {
                        let t = frame(t)
                        if !here.contains(where: { abs($0.0 - t) < 0.001 }) {
                            here.append(
                                (
                                    t,
                                    beats.isEmpty
                                        ? 0
                                        : beats.filter { abs($0.t - t) < 0.02 }.map { 0.5 * (1 - Double($0.s)) }.min()
                                            ?? 0.6
                                ))
                        }
                    }
                    if exact[j] {
                        for r in rows[rows.count - 1] { fit(r.t + want[j]) }
                    }
                    // Where a shot has to end because its footage does, even if there is no beat near.
                    else if want[j] * k > most[j] + 0.001 {
                        for r in rows[rows.count - 1] { fit(r.t + most[j] - 0.5 / Renderer.fps) }
                    }
                    if j + 1 == q - 1, !exact[j + 1], want[j + 1] * k > most[j + 1] + 0.001 {
                        fit(cuts[q] - most[j + 1] + 0.5 / Renderer.fps)
                    }
                    if exact[j + 1] {
                        var end = j + 1
                        var back = 0.0
                        while end < q, exact[end] {
                            back += want[end]
                            end += 1
                        }
                        if end == q { fit(cuts[q] - back) }
                    }
                }
                let last = rows[rows.count - 1]
                rows.append(
                    here.map { t, c in
                        let costs = last.map { $0.c + strain(j, t - $0.t) }
                        let m = costs.indices.min { costs[$0] < costs[$1] }!
                        return (t, costs[m] + c, m)
                    })
            }
            var i = 0
            for j in stride(from: q, to: p, by: -1) {
                let row = rows[j - p]
                if j == q { i = row.indices.min { row[$0].c < row[$1].c }! }
                cuts[j] = row[i].t
                i = row[i].from
            }
        }
        return cuts
    }

    /// The moment the music opens up: the biggest quiet-to-loud jump on a cut.
    static func drop(_ cuts: [Double], _ loud: (Double, Double) -> Float, _ total: Double) -> Int? {
        let c = cuts.indices.filter { cuts[$0] > min(20, total * 0.14) && cuts[$0] < min(110, total * 0.62) }
        func jump(_ i: Int) -> Float { loud(cuts[i], cuts[i] + 1.2) / max(0.004, loud(cuts[i] - 1.0, cuts[i] - 0.05)) }
        guard let i = c.max(by: { jump($0) < jump($1) }), jump(i) > 1.8 else { return nil }
        return i
    }

    /// An upright cut of a wide shot can lose the hand that is doing the work. Keep hand and face together if they fit;
    /// if not, a long shot starts on the hand and moves over to the face, and a short one stays with the hand.
    static func reach(_ w: [FrameInfo], aspect: Double, long: Bool) -> (Double, Double)? {
        let slice = 9.0 / 16 / aspect
        guard slice < 0.95 else { return nil }
        var hands: [Double] = []
        var faces: [Double] = []
        for f in w where f.action > 0.6 {
            guard let b = f.body, let l = b.lw, let r = b.rw, let face = b.nose ?? b.neck else { continue }
            hands.append(Double(abs(l.x - face.x) > abs(r.x - face.x) ? l.x : r.x) / aspect)
            faces.append(Double(face.x) / aspect)
        }
        guard hands.count > 1 else { return nil }
        let hand = Action.middle(hands)
        let face = Action.middle(faces)
        let toward = hand < face ? 1.0 : -1.0
        if abs(hand - face) < slice * 0.7 { return ((hand + face) / 2, (hand + face) / 2) }
        let onHand = hand + toward * slice * 0.18
        return long ? (onHand, face - toward * slice * 0.1) : (onHand, onHand)
    }

    /// Straight-line camera move that keeps the subject in frame.
    static func path(_ w: [FrameInfo]) -> (CGPoint, CGPoint) {
        let ppl = w.filter { $0.person != nil }
        let pts: [(Double, CGPoint)] =
            ppl.count * 3 >= w.count && !ppl.isEmpty
            ? ppl.map { f in
                let p = f.person!
                let far = max(0, 0.3 - p.height)
                return (f.t, CGPoint(x: p.midX * 0.75 + f.focus.x * 0.25, y: p.midY - far * 0.35))
            }
            : w.map { ($0.t, CGPoint(x: 0.5 + ($0.focus.x - 0.5) * 0.45, y: 0.5 + ($0.focus.y - 0.5) * 0.3)) }
        guard let a = w.first?.t, let b = w.last?.t, !pts.isEmpty else {
            return (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.5))
        }
        let n = Double(pts.count)
        let mt = pts.map(\.0).reduce(0, +) / n
        func fit(_ k: (CGPoint) -> CGFloat) -> (Double, Double) {
            let m = pts.map { Double(k($0.1)) }.reduce(0, +) / n
            let vv = pts.map { ($0.0 - mt) * ($0.0 - mt) }.reduce(0, +)
            var g = pts.map { ($0.0 - mt) * (Double(k($0.1)) - m) }.reduce(0, +) / max(vv, 1e-6)
            if pts.count < 3 || abs(g) * (b - a) < 0.07 { g = 0 }  // hold still unless the subject really travels
            return (clamp(m + g * (a - mt), 0.05, 0.95), clamp(m + g * (b - mt), 0.05, 0.95))
        }
        let x = fit(\.x)
        let y = fit(\.y)
        return (CGPoint(x: x.0, y: y.0), CGPoint(x: x.1, y: y.1))
    }
}
