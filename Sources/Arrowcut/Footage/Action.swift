import Foundation
import Vision

/// Where a person's joints are, in units of the picture's height, origin bottom-left.
struct Body: Sendable, Codable {
    var nose, neck, root, ls, rs, lw, rw: CGPoint?
    /// Neck to hips, and shoulder to shoulder. Both grow as someone comes closer.
    var torso: Double? { Body.gap(neck, root) }
    var shoulders: Double? { Body.gap(ls, rs) }
    static func gap(_ a: CGPoint?, _ b: CGPoint?) -> Double? {
        guard let a, let b else { return nil }
        return hypot(a.x - b.x, a.y - b.y)
    }

    static func read(_ all: [VNHumanBodyPoseObservation]?, aspect: Double) -> Body? {
        func height(_ o: VNHumanBodyPoseObservation) -> Double {
            let y = ((try? o.recognizedPoints(.all)) ?? [:]).values.filter { $0.confidence > 0.2 }.map(\.y)
            return (y.max() ?? 0) - (y.min() ?? 0)
        }
        guard let o = all?.max(by: { height($0) < height($1) }), let p = try? o.recognizedPoints(.all) else {
            return nil
        }
        func at(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let q = p[j], q.confidence > 0.15 else { return nil }
            return CGPoint(x: q.x * aspect, y: q.y)
        }
        return Body(
            nose: at(.nose), neck: at(.neck), root: at(.root), ls: at(.leftShoulder), rs: at(.rightShoulder),
            lw: at(.leftWrist), rw: at(.rightWrist))
    }

    /// 0...1: one arm stretched out level, the other hand at the face. A full draw, or the wind-up of a throw or a swing.
    func aim(_ size: Double) -> Float {
        guard let neck, let lw, let rw, size > 0.01 else { return 0 }
        let face = nose ?? CGPoint(x: neck.x, y: neck.y + 0.25 * size)
        func side(_ front: CGPoint, _ rear: CGPoint) -> Double {
            let reach = hypot(front.x - neck.x, front.y - neck.y) / size
            let tilt = abs(front.y - neck.y) / size
            return reach - tilt - 0.8 * max(0, hypot(rear.x - face.x, rear.y - face.y) / size - 0.35)
        }
        let pose = clamp((max(side(lw, rw), side(rw, lw)) - 0.1) / 0.7, 0, 1)
        let hands = clamp(((min(lw.y, rw.y) - neck.y) / size + 0.55) / 0.5, 0, 1)
        return Float(0.5 * pose + 0.5 * hands)
    }
}

/// Something worth building a shot around.
struct Moment: Sendable, Codable {
    enum Kind: String, Sendable, Codable { case aim, near, ride, burst }
    var kind: Kind
    var t: Double  // the instant itself, such as the release
    var from: Double  // what the shot must contain
    var to: Double
    var power: Float
    var hit: Double? = nil  // when exactly the arrow leaves, if it does
    var sure: Float? = nil  // and how sure that is; nothing if nobody looked yet
}

enum Action {
    /// Something close reaching into the view: a bow raised in front of a helmet camera, a hand, a handlebar.
    static func near(_ o: VNInstanceMaskObservation?) -> Bool {
        guard let m = o?.instanceMask else { return false }
        CVPixelBufferLockBaseAddress(m, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(m, .readOnly) }
        let w = CVPixelBufferGetWidth(m)
        let h = CVPixelBufferGetHeight(m)
        let row = CVPixelBufferGetBytesPerRow(m)
        guard let p = CVPixelBufferGetBaseAddress(m)?.assumingMemoryBound(to: UInt8.self) else { return false }
        var n = 0
        var top = h
        var x0 = w
        var x1 = 0
        for y in 0..<h {
            for x in 0..<w where p[y * row + x] > 0 {
                n += 1
                top = min(top, y)
                x0 = min(x0, x)
                x1 = max(x1, x)
            }
        }
        guard n > 0 else { return false }
        return Double(n) > 0.008 * Double(w * h) && Double(top) < 0.45 * Double(h) && Double(x1 - x0) > 0.1 * Double(w)
    }

    static func smooth(_ v: [Float]) -> [Float] {
        v.indices.map { i in (v[max(i - 1, 0)] + 2 * v[i] + v[min(i + 1, v.count - 1)]) / 4 }
    }
    static func middle(_ v: [Double], _ p: Double = 0.5) -> Double {
        v.isEmpty ? 0 : v.sorted()[Int(Double(v.count - 1) * p)]
    }

    /// Filmed from the saddle, a bike or a car: hardly anybody in view, and things close by reaching into it.
    static func isRiding(_ f: [FrameInfo]) -> Bool { few(f) && f.filter(\.near).count >= 3 }
    static func few(_ f: [FrameInfo]) -> Bool { f.filter { $0.body?.neck != nil }.count * 5 < f.count * 2 }

    /// Marks the frames that are never worth showing and finds the moments that are.
    static func read(_ f: inout [FrameInfo], riding known: Bool = false) -> [Moment] {
        let n = f.count
        guard n > 3 else { return [] }
        let torsos = f.compactMap { $0.body?.torso }
        let widths = f.compactMap { $0.body?.shoulders }
        let torso = middle(torsos)
        let width = middle(widths)
        let size = torsos.count * 7 >= n ? torso : max(torso, width * 2)
        let seen = Double(f.filter { $0.body?.neck != nil }.count) / Double(n)
        // The person stays at one distance, so the camera was put down and left to record.
        // Turning sideways narrows the shoulders, so either measure holding steady is enough.
        func steady(_ v: [Double]) -> Bool { v.count * 2 > n && middle(v, 0.7) < middle(v, 0.3) * 1.3 }
        let byTorso = steady(torsos)
        let byWidth = steady(widths)
        let parked = seen > 0.6 && (byTorso || byWidth)
        let skies = Double(f.filter { $0.sky > 0.5 }.count) / Double(n)
        let riding = known || isRiding(f)
        func label(_ i: Int, _ k: String) -> Float { f[i].labels[k] ?? 0 }

        for i in f.indices {
            let b = f[i].body
            let horse = label(i, "horse") > 0.5
            let tall = f[i].person.map { Double($0.height) } ?? 0
            // Most of this clip shows sky and this frame doesn't: the camera has dropped to the ground.
            f[i].down =
                skies > 0.4 && f[i].sky < 0.3 && !horse && (tall < 0.25 || (f[i].person?.maxY ?? 0) < 0.62)
                && label(i, "indoor") < 0.3
            var bad = f[i].down
            if parked {
                let grown = max(byTorso ? (b?.torso ?? 0) / torso : 0, byWidth ? (b?.shoulders ?? 0) / width : 0)
                // Walking up to the camera, or not there.
                if grown > 1.2 || b?.neck == nil || b?.nose == nil { bad = true }
            }
            if riding, !horse, label(i, "people") > 0.4 || tall > 0.2 { bad = true }  // bystanders seen from the saddle
            if let p = f[i].person, p.maxY < 0.45, p.minY < 0.05 { bad = true }  // only the top of somebody's head
            if f[i].luma < 0.06 || f[i].luma > 0.94 { bad = true }
            f[i].bad = bad
        }
        // One odd frame is a misreading, and a second or so between bad stretches is too short to use.
        let raw = f.map(\.bad)
        for i in f.indices where raw[i] { if !(i > 0 && raw[i - 1]) && !(i + 1 < n && raw[i + 1]) { f[i].bad = false } }
        var last: Int?
        for i in f.indices where f[i].bad {
            if let k = last, f[i].t - f[k].t < 1.6 { for j in k..<i { f[j].bad = true } }
            last = i
        }

        var out: [Moment] = []
        let step = (f[n - 1].t - f[0].t) / Double(n - 1)
        func peaks(_ v: [Float], over: Float, gap: Double) -> [Int] {
            let tops = v.indices.filter { i in v[i] >= over && v[i] >= (v[max(0, i - 3)...min(n - 1, i + 3)].max() ?? 0)
            }.sorted { v[$0] > v[$1] }
            return tops.reduce(into: [Int]()) { k, i in
                if k.allSatisfy({ abs(f[$0].t - f[i].t) >= gap }) { k.append(i) }
            }
        }
        // 1. Aiming, then letting go: the arms hold, then drop.
        let aim = smooth(f.map { $0.body?.aim(size) ?? 0 })
        for i in f.indices { f[i].action = aim[i] }
        for i in peaks(aim, over: 0.6, gap: 1.2) where !f[i].bad {
            var end = i
            while end + 1 < n, aim[end + 1] >= aim[i] * 0.72, f[end + 1].t - f[i].t < 1.6 { end += 1 }
            var start = i
            while start > 0, aim[start - 1] >= aim[i] * 0.72, f[i].t - f[start - 1].t < 1.6 { start -= 1 }
            let go = f[end].t + step / 2
            out.append(Moment(kind: .aim, t: go, from: max(f[start].t, go - 0.7), to: go + 0.3, power: min(1, aim[i])))
        }
        // 2. Something close comes into a riding or driving view
        var i = 0
        while i < n {
            guard riding, f[i].near, !f[i].bad else {
                i += 1
                continue
            }
            var j = i
            while j + 1 < n, f[j + 1].near || (j + 2 < n && f[j + 2].near), !f[j + 1].bad { j += 1 }
            if j > i {
                let mid = (f[i].t + f[j].t) / 2
                out.append(Moment(kind: .near, t: mid, from: mid - 0.3, to: mid + 0.3, power: 0.75))
            }
            i = j + 1
        }
        // 3. Horse and rider close by, seen from outside: a pass lasts a few seconds and can fill several shots.
        i = 0
        while i < n {
            func pass(_ k: Int) -> Bool {
                label(k, "horse") > 0.5 && (label(k, "people") > 0.3 || label(k, "equestrian") > 0.15) && !f[k].bad
            }
            guard pass(i) else {
                i += 1
                continue
            }
            var j = i
            while j + 1 < n, pass(j + 1) || (j + 2 < n && pass(j + 2)) { j += 1 }
            if f[j].t - f[i].t > 0.8 {
                var t = f[i].t + 0.6
                while t < f[j].t {
                    let k = f.lastIndex { $0.t <= t } ?? i
                    out.append(
                        Moment(kind: .ride, t: t, from: t - 0.3, to: t + 0.3, power: 0.6 + 0.5 * label(k, "horse")))
                    t += 1.0
                }
            }
            i = j + 1
        }
        // 4. No pose or label explains this footage, so fall back on sudden bursts of movement.
        if out.isEmpty {
            let mv = smooth(f.map(\.motion))
            let usual = Float(middle(mv.map(Double.init)))
            let top = Float(middle(mv.map(Double.init), 0.97))
            if top > usual * 1.8, top > 0.03 {
                for i in peaks(mv, over: max(usual * 1.8, top * 0.8), gap: 2.0) where !f[i].bad {
                    out.append(Moment(kind: .burst, t: f[i].t, from: f[i].t - 0.4, to: f[i].t + 0.4, power: 0.45))
                }
            }
        }
        out.sort { $0.t < $1.t }
        // A camera left to record catches the setting up and the walking back too.
        let aims = out.filter { $0.kind == .aim }
        if parked, aims.count > 1, let a = aims.first, let z = aims.last {
            for i in f.indices where f[i].t < a.from - 1.2 || f[i].t > z.to + 0.2 { f[i].bad = true }
        }
        return out
    }
}
