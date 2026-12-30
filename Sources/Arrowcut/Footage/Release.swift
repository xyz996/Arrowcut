import AVFoundation

/// Finds the instant the arrow leaves the bow. Watching for poses four times a second tells only roughly when that is; here
/// every frame and every millisecond counts: the string snaps, and the picture jumps after being held still.
enum Release {
    struct Found: Sendable { var t: Double, sure: Float, eye: Float, ear: Float }
    /// Less sure than this, there was no arrow, or no telling when.
    static let enough: Float = 1

    /// `go` is about when the arms come down.
    static func find(_ c: Clip, near go: Double) async -> Found? {
        let from = max(0, go - 0.8)
        let to = min(c.duration, go + 0.75)
        guard to - from > 0.6, let (times, jumps) = await look(c, from, to), times.count > 12 else { return nil }
        /// How much more the picture changes just after an instant than while it was held still.
        func eye(_ t: Double) -> Float {
            var was: [Float] = []
            var now: [Float] = []
            for (i, x) in times.enumerated() {
                if x > t - 0.22, x < t - 0.02 {
                    was.append(jumps[i])
                } else if x >= t - 0.012, x < t + 0.07 {
                    now.append(jumps[i])
                }
            }
            guard was.count > 2, !now.isEmpty else { return 0 }
            was.sort()
            return clamp(log2((now.reduce(0, +) / Float(now.count) + 0.4) / (was[was.count * 7 / 10] + 0.4)), 0, 4)
        }
        func late(_ t: Double) -> Float { Float(abs(t - go + 0.08)) * 1.2 }
        let first = max(from + 0.25, go - 0.45)
        let last = to - 0.08
        var top: Found?
        for s in await snaps(c, from, to) where s.t > first && s.t < last {
            let e = eye(s.t)
            let sure = 0.45 * min(s.loud, 6) + e - late(s.t)
            if top == nil || sure > top!.sure { top = Found(t: s.t, sure: sure, eye: e, ear: s.loud) }
        }
        if let top, top.sure >= enough { return top }
        // Nothing to hear: silent footage, wind, music. Then the picture has to be clear about it.
        for t in times where t > first && t < last {
            let e = eye(t)
            let sure = e - late(t) - 0.2
            if top == nil || sure > top!.sure { top = Found(t: t, sure: sure, eye: e, ear: 0) }
        }
        return top
    }

    /// Finds the releases among the moments of all clips that weren't looked at yet.
    static func look(_ info: inout [ClipInfo], tell: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        let todo = info.indices.flatMap { i in
            info[i].moments.indices.filter { info[i].moments[$0].kind == .aim && info[i].moments[$0].sure == nil }.map {
                (i, $0, info[i].clip, info[i].moments[$0].t)
            }
        }
        guard !todo.isEmpty else { return false }
        var found: [(Int, Found?)] = []
        try await withThrowingTaskGroup(of: (Int, Found?).self) { g in
            var it = todo.indices.makeIterator()
            func go() {
                if let k = it.next() {
                    g.addTask {
                        let x = todo[k]
                        let r = await find(x.2, near: x.3)
                        try Task.checkCancellation()
                        return (k, r)
                    }
                }
            }
            for _ in 0..<5 { go() }
            while let x = try await g.next() {
                found.append(x)
                tell(Double(found.count) / Double(todo.count))
                go()
            }
        }
        for (k, r) in found {
            let (i, m, _, _) = todo[k]
            info[i].moments[m].sure = r?.sure ?? 0
            info[i].moments[m].hit = r.flatMap { $0.sure >= enough ? $0.t : nil }
        }
        return true
    }
    /// The clearest release anywhere in a piece of a clip, for a shot picked by hand.
    static func search(_ c: ClipInfo, _ a: Double, _ b: Double) async -> Double? {
        let known = c.moments.filter { m in m.hit.map { $0 > a + 0.1 && $0 < b - 0.1 } ?? false }.max {
            ($0.sure ?? 0) < ($1.sure ?? 0)
        }
        if let known { return known.hit }
        // Not every release shows somebody aiming: the bow can be the rider's own.
        var top: Found?
        for t in stride(from: a + 0.5, through: max(a + 0.5, b - 0.3), by: 0.9) {
            if Task.isCancelled { return nil }
            if let f = await find(c.clip, near: t), f.t > a + 0.1, f.t < b - 0.1, f.ear > 0 ? f.ear > 3 : f.eye > 1.5,
                top == nil || f.ear * 0.45 + f.eye > top!.ear * 0.45 + top!.eye
            {
                top = f
            }
        }
        return top?.t
    }

    /// Sudden loud sounds: when each starts, and how much louder it is than what was before it.
    private static func snaps(_ c: Clip, _ from: Double, _ to: Double) async -> [(t: Double, loud: Float)] {
        guard c.hasAudio, let raw = try? await PCM.load(c.url, from: from, length: to - from), raw.count > 9600 else {
            return []
        }
        let p = raw.biquad(PCM.highpass(1200))
        let step = 0.002
        let v = stride(from: 0.0, to: p.seconds - step, by: step).map { p.rms($0, $0 + step) + 1.5e-4 }
        guard let most = v.max() else { return [] }
        var out: [(t: Double, loud: Float)] = []
        for i in 60..<max(60, v.count - 8) {
            // What came before, leaving out the last instant, in which it may already have begun.
            let before = v[(i - 60)..<(i - 1)].reduce(0, +) / 59
            let peak = v[i..<(i + 7)].max()!
            guard peak > most * 0.25, v[i] > before * 2.5, v[i] > peak * 0.2 else { continue }
            if let l = out.last, from + Double(i) * step - l.t < 0.06 { continue }
            out.append((from + Double(i) * step, log2(peak / before)))
        }
        return out
    }

    /// How much the picture changes from frame to frame where it changes most, apart from what the whole picture does.
    private static func look(_ c: Clip, _ from: Double, _ to: Double) async -> ([Double], [Float])? {
        let a = AVURLAsset(url: c.url)
        guard let t = try? await a.loadTracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: a) else {
            return nil
        }
        let size = (try? await t.load(.naturalSize)) ?? c.size
        let w = 256
        let h = max(32, Int(256 * size.height / max(1, size.width)) / 16 * 16)
        let o = AVAssetReaderTrackOutput(
            track: t,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            ])
        o.alwaysCopiesSampleData = false
        r.add(o)
        r.timeRange = CMTimeRange(
            start: CMTime(seconds: from, preferredTimescale: 60000), end: CMTime(seconds: to, preferredTimescale: 60000)
        )
        guard r.startReading() else { return nil }
        var was: [UInt8] = []
        var times: [Double] = []
        var out: [Float] = []
        let bw = 16
        let bh = 16
        let cols = w / bw
        let rows = h / bh
        while let s = o.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
            CVPixelBufferLockBaseAddress(b, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            guard let p = CVPixelBufferGetBaseAddressOfPlane(b, 0)?.assumingMemoryBound(to: UInt8.self) else {
                continue
            }
            let line = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
            var now = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w { now[y * w + x] = p[y * line + x] } }
            if !was.isEmpty {
                var blocks = [Float](repeating: 0, count: cols * rows)
                for y in 0..<rows * bh {
                    for x in 0..<cols * bw {
                        blocks[y / bh * cols + x / bw] += Float(abs(Int(now[y * w + x]) - Int(was[y * w + x])))
                    }
                }
                blocks.sort()
                let top = blocks.suffix(max(1, blocks.count / 12))
                let mid = blocks[blocks.count / 2]
                times.append(s.presentationTimeStamp.seconds)
                out.append((top.reduce(0, +) / Float(top.count) - mid) / Float(bw * bh))
            }
            was = now
        }
        return (times, out)
    }
}
