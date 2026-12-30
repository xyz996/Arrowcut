import AVFoundation
import AppKit

/// Draws the same moments from the preview and from the finished video and returns the largest difference.
/// `--title`, `--name`, `--line`, `--logo` and `--ending` for the tests that make a video, `--plain` for no slow motion of its own.
func named(_ s: inout Settings) {
    func text(_ n: String) -> String? { args.firstIndex(of: n).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
    s.title = text("--title") ?? ""
    s.name = text("--name") ?? s.name
    s.line = text("--line") ?? ""
    s.logo = text("--logo").map { URL(fileURLWithPath: $0) }
    s.ending = args.contains("--ending")
    s.release = !args.contains("--plain")
}
@MainActor func comparePreview(_ dir: URL, _ secs: Double) async throws -> Double {
    var s = Settings()
    s.length = secs
    s.namedCopies = false
    s.youtube = false
    named(&s)
    if let k = args.firstIndex(of: "--style"), let t = Template(rawValue: args[k + 1]) { s.template = t }
    var d = try await Pipeline.prepare(try await Analyzer.scan(dir).clips, s) { _ in }
    // Rearranged, so the music was cut again too.
    if let b = d.board, let k = b.drop, k + 1 < b.slots.count {
        d.board!.move(k + 1, to: 0)
        d.board!.move(k + 1, to: 1)
    } else {
        d.board!.move(0, to: 2)
    }
    // With pieces from the library, and a shot cut from-to at odd times, one of them in slow motion if a clip allows it.
    var hand: [Int] = []
    if let b = d.board {
        let c = b.slots[2].take.clip
        let q = b.info.indices.first { b.info[$0].clip.fps >= 48 } ?? 0
        let t = b.suggest(q)
        d.board!.insert(t, at: 1)
        d.board!.insert(b.piece(q, t.a + 0.013, t.a + 1.317, speed: b.speeds(q).last!), at: 4)
        d.board!.trim(3, to: b.piece(c, 1.217, 2.984))
        d.board!.insert(b.suggest(c), at: d.board!.slots.count)
        hand = d.board!.slots.indices.filter { d.board!.slots[$0].exact }
        print("cut by hand: shots", hand.map { $0 + 1 }, "film", d.board!.cuts.last!, "s")
    }
    let o = try await Pipeline.make(d, in: dir, s) { _ in }
    let shots = d.board!.shots
    print(
        "music", d.board!.score.parts.map { String(format: "%.2f-%.2f", $0.from, $0.to) }, "drop",
        d.board!.drop.map { d.board!.cuts[$0] } ?? -1)
    let p = Preview()
    var worst = 0.0
    var apart = 0
    func pixels(_ im: CGImage) -> [UInt8] {
        var v = [UInt8](repeating: 0, count: 320 * 320 * 4)
        CGContext(
            data: &v, width: 320, height: 320, bitsPerComponent: 8, bytesPerRow: 1280, space: Grader.space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(
                im, in: CGRect(x: 0, y: 0, width: 320, height: 320))
        return v
    }
    for (tall, film) in [(false, o.films[0]), (true, o.films[1])] {
        let item = try await p.film(shots, d.info, s, d.board!.score, tall: tall)
        let a = AVAssetImageGenerator(asset: item.asset)
        let b = AVAssetImageGenerator(asset: AVURLAsset(url: film))
        a.videoComposition = item.videoComposition
        for g in [a, b] {
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
        }
        for (k, x) in shots.enumerated() {
            let points: [Double] = [x.from + 1.0 / 30, (x.from + x.to) / 2, x.to - 1.0 / 30]
            for at in points {
                let t = CMTime(value: CMTimeValue((at * 30).rounded()) * 20 + 4, timescale: 600)
                let u = pixels(try await a.image(at: t).image)
                let v = pixels(try await b.image(at: t).image)
                var sum = 0
                for j in u.indices { sum += abs(Int(u[j]) - Int(v[j])) }
                let off = Double(sum) / Double(u.count)
                // In fast footage the two may be a single picture apart; that can't be seen.
                if off > 3 {
                    var near = off
                    for k in [-1.0, 1] {
                        let y = pixels(
                            try await b.image(at: CMTime(seconds: t.seconds + k / 30, preferredTimescale: 600)).image)
                        var n = 0
                        for j in u.indices { n += abs(Int(u[j]) - Int(y[j])) }
                        near = min(near, Double(n) / Double(u.count))
                    }
                    if near < 3, near < off * 0.7 {
                        apart += 1
                        continue
                    }
                }
                worst = max(worst, off)
                if off > 3, let k = args.firstIndex(of: "--keep") {
                    let dir = URL(fileURLWithPath: args[k + 1])
                    let n = "\(tall ? "tall" : "wide")-\(Int((at * 30).rounded()))"
                    for (g, q) in [(a, "preview"), (b, "film")] {
                        for d in -1...1 {
                            Analyzer.writeJPEG(
                                try await g.image(
                                    at: CMTime(seconds: t.seconds + Double(d) / 30, preferredTimescale: 600)
                                ).image, dir.appendingPathComponent("\(n)-\(q)\(d + 1).jpg"), quality: 0.8)
                        }
                    }
                    print(
                        "shot starts", x.from, "source", x.start, "speed", x.speed,
                        d.info[x.clip].clip.url.lastPathComponent, d.info[x.clip].clip.fps)
                }
                if off > 3 {
                    print(
                        String(
                            format: "shot %d %@ at %.2f differs by %.1f of 255", k + 1, tall ? "tall" : "wide", at, off)
                    )
                }
            }
        }
        // While titles come, stand and go, and through every moment of slow motion.
        let end = shots.last!.to
        var bent: [Double] = []
        for x in shots {
            if let h = x.hit {
                let m = x.from + x.film(at: h)
                for d in [-0.15, 0.0, 0.2, 0.5, 0.9] where m + d > x.from && m + d < x.to - 0.04 { bent.append(m + d) }
            }
        }
        var sum = [0.0, 0.0]
        var most = [0.0, 0.0]
        let over: [Double] =
            s.title.isEmpty && !s.ending ? [] : [0.5, 0.9, 2, 3.5] + [2.9, 2.5, 1.2, 0.3].map { end - $0 }
        for (n, list) in [over, bent].enumerated() {
            for at in list {
                let t = CMTime(value: CMTimeValue((at * 30).rounded()) * 20 + 4, timescale: 600)
                let x = try await a.image(at: t).image
                let y = try await b.image(at: t).image
                let u = pixels(x)
                let v = pixels(y)
                var d = 0
                for j in u.indices { d += abs(Int(u[j]) - Int(v[j])) }
                let off = Double(d) / Double(u.count)
                sum[n] += off / Double(list.count)
                most[n] = max(most[n], off)
                if let k = args.firstIndex(of: "--keep") {
                    for (im, q) in [(x, "preview"), (y, "film")] {
                        Analyzer.writeJPEG(
                            im,
                            URL(fileURLWithPath: args[k + 1]).appendingPathComponent(
                                String(
                                    format: "%@-%@-%05.2f-%@.jpg", n == 0 ? "title" : "slow", tall ? "tall" : "wide",
                                    at, q)), quality: 0.85)
                    }
                }
            }
        }
        print(
            tall ? "tall" : "wide",
            String(
                format:
                    "titles differ by %.1f, at most %.1f, over %d pictures; slow moments by %.1f, at most %.1f, over %d",
                sum[0], most[0], over.count, sum[1], most[1], bent.count))
        // The clip on its own, as it is shown while cutting: the same picture at the same place.
        for i in hand {
            let x = shots[i]
            let t = d.board!.slots[i].take
            var y = x
            y.speed = 1
            y.from = t.a
            y.to = t.a + t.len
            y.blackLead = 0
            let alone = try await p.film([Preview.all(y, d.info)], d.info, s, .silent, tall: tall, as: y)
            let g = AVAssetImageGenerator(asset: alone.asset)
            g.videoComposition = alone.videoComposition
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            // The film fades out at its very end and the clip doesn't, so look before that.
            let bright = i == shots.count - 1 ? max(0, x.length - Renderer.fadeOut(s) - 0.05) : x.length
            for at in [0.1, 0.6] {
                let film = (min(x.length * at, bright) * 30).rounded(.down) / 30
                // A clip on its own has no titles over it.
                if (!s.title.isEmpty && x.from + film < 4) || (s.ending && x.from + film > end - 3.2) { continue }
                let v = pixels(
                    try await b.image(at: CMTime(seconds: x.from + film + 0.007, preferredTimescale: 600)).image)
                var off = 999.0
                for k in [0, -0.5, 0.5, -1.0, 1] {
                    let u = pixels(
                        try await g.image(
                            at: CMTime(seconds: t.a + film * x.speed + k / 30 + 0.007, preferredTimescale: 600)
                        ).image)
                    var sum = 0
                    for j in u.indices { sum += abs(Int(u[j]) - Int(v[j])) }
                    off = min(off, Double(sum) / Double(u.count))
                }
                if off > 3 {
                    print(
                        String(
                            format: "shot %d %@: the clip on its own differs by %.1f", i + 1, tall ? "tall" : "wide",
                            off))
                }
                worst = max(worst, off)
            }
        }
        // How fast the preview can draw, against the 30 pictures a second it needs.
        let r = try AVAssetReader(asset: item.asset)
        let w = AVAssetReaderVideoCompositionOutput(
            videoTracks: try await item.asset.loadTracks(withMediaType: .video), videoSettings: nil)
        w.videoComposition = item.videoComposition
        r.add(w)
        r.startReading()
        let t0 = Date()
        var n = 0
        while w.copyNextSampleBuffer() != nil { n += 1 }
        print(
            tall ? "tall" : "wide",
            String(
                format: "%.0f pictures a second, %d of %d", Double(n) / Date().timeIntervalSince(t0), n,
                Int((shots.last!.to * 30).rounded())), r.error?.localizedDescription ?? "")
    }
    // The same music at the same time: planned, in the preview, and in the finished video.
    func loud(_ p: PCM) -> [Double] {
        stride(from: 0.0, to: shots.last!.to - 1.2, by: 0.02).map { log(Double(p.rms($0, $0 + 0.04)) + 1e-3) }
    }
    func match(_ a: [Double], _ b: [Double]) -> (Double, Double) {
        func alike(_ k: Int) -> Double {
            let i = max(0, -k)..<min(a.count, b.count - k)
            let x = i.map { a[$0] }
            let y = i.map { b[$0 + k] }
            let mx = x.reduce(0, +) / Double(x.count)
            let my = y.reduce(0, +) / Double(y.count)
            let c = zip(x, y).map { ($0 - mx) * ($1 - my) }.reduce(0, +)
            let sx = x.map { ($0 - mx) * ($0 - mx) }.reduce(0, +)
            let sy = y.map { ($0 - my) * ($0 - my) }.reduce(0, +)
            return c / (sx * sy).squareRoot()
        }
        let k = (-25...25).max { alike($0) < alike($1) }!
        return (alike(k), Double(k) * 0.02)
    }
    let item = try await p.film(shots, d.info, s, d.board!.score, tall: false)
    let r = try AVAssetReader(asset: item.asset)
    let w = AVAssetReaderAudioMixOutput(
        audioTracks: try await item.asset.loadTracks(withMediaType: .audio),
        audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: PCM.rate,
            AVNumberOfChannelsKey: 2,
        ])
    w.audioMix = item.audioMix
    r.add(w)
    r.startReading()
    var heard = PCM()
    while let x = w.copyNextSampleBuffer(), let b = CMSampleBufferGetDataBuffer(x) {
        let n = CMBlockBufferGetDataLength(b) / 4
        var v = [Float](repeating: 0, count: n)
        CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: &v)
        for i in stride(from: 0, to: n - 1, by: 2) {
            heard.l.append(v[i])
            heard.r.append(v[i + 1])
        }
    }
    let made = try await PCM.load(o.films[0])
    // Without music the video brings every shot to the same loudness, which the preview doesn't.
    if d.board!.score.reel == nil {
        print(
            "sound of whole shots, video above preview in dB:",
            shots.map { x in
                String(
                    format: x.hit == nil ? "%.0f" : "%.0f (slowed)",
                    20
                        * log10(
                            Double(
                                max(1e-6, made.rms(x.from + 0.1, x.to - 0.1))
                                    / max(1e-6, heard.rms(x.from + 0.1, x.to - 0.1)))))
            }.joined(separator: ", "))
    }
    // Slowed down for a moment: no gap, no click, and the preview as loud as the video at every instant.
    for x in shots {
        if let h = x.hit {
            let m = x.from + x.film(at: h)
            let from = max(x.from + 0.05, m - 0.8)
            let to = min(x.to - 0.05, m + 1.4)
            func curve(_ p: PCM) -> [Double] {
                stride(from: from, to: to - 0.04, by: 0.02).map { log(Double(p.rms($0, $0 + 0.04)) + 1e-4) }
            }
            func click(_ p: PCM) -> Double {
                let i = Int(from * PCM.rate)
                let j = min(p.count - 2, Int(to * PCM.rate))
                var worst = 0.0
                // A click bends the wave far more sharply than the sound around it does.
                for a in stride(from: i, to: j - 960, by: 480) {
                    var big: Float = 0
                    var sum: Float = 0
                    for k in a..<a + 960 {
                        let v = abs(p.l[k + 1] - 2 * p.l[k] + p.l[k - 1])
                        big = max(big, v)
                        sum += v
                    }
                    worst = max(worst, Double(big / max(1e-6, sum / 960)))
                }
                return worst
            }
            let a = curve(heard)
            let b = curve(made)
            let off = zip(a, b).map { abs($0 - $1) * 8.7 }.sorted()
            let gap = { (c: [Double]) in c.filter { $0 < log(3e-4) }.count }
            print(
                String(
                    format:
                        "sound of the slow moment at %.2f: preview and video %.1f dB apart, at most %.1f; silent %d and %d of %d; sharpest %.0f and %.0f times the usual; loudest at %.2f and %.2f",
                    m, off[off.count / 2], off.last!, gap(a), gap(b), a.count, click(heard), click(made),
                    from + 0.02 * Double(a.firstIndex(of: a.max()!)!), from + 0.02 * Double(b.firstIndex(of: b.max()!)!)
                ))
        }
    }
    if d.board!.score.reel == nil {
        p.close()
        print(
            String(
                format: "largest difference %.2f of 255 over %d shots, %d pictures one frame apart", worst, shots.count,
                apart))
        return worst
    }
    let plan = loud(d.board!.score.pcm())
    let film = match(plan, loud(made))
    let pre = match(plan, loud(heard))
    print(
        String(
            format: "sound: finished video %.0f%% like the planned music, %.2f s off; preview %.0f%%, %.2f s off",
            film.0 * 100, film.1, pre.0 * 100, pre.1))
    if film.0 < 0.85 || pre.0 < 0.85 || abs(film.1) > 0.021 || abs(pre.1) > 0.021 {
        print("SOUND DIFFERS")
        worst = 99
    }
    p.close()
    print(
        String(
            format: "largest difference %.2f of 255 over %d shots, %d pictures one frame apart", worst, shots.count,
            apart))
    return worst
}

/// Pieces of clips at every speed: their rules, and short videos made of them.
@MainActor func checkSpeeds(_ dir: URL, seen: URL?, out: URL, only: [String]?, rates: [Double]?) async throws -> Int {
    let clips = try await Analyzer.scan(dir).clips
    var s = Settings()
    s.length = 20
    s.template = .natural
    var wrong = 0
    func rule(_ ok: Bool, _ t: @autoclosure () -> String) {
        if !ok {
            wrong += 1
            print("WRONG ", t())
        }
    }
    let known = seen.flatMap { try? Data(contentsOf: $0) }.flatMap {
        try? PropertyListDecoder().decode(Footage.self, from: $0)
    }?.draft(for: clips)
    let d = try await Pipeline.prepare(clips, s, known: known) { _ in }
    let b = d.board!
    let info = b.info
    var count = 0
    // The rules, for many pieces of every clip.
    for c in info.indices {
        for v in b.speeds(c) {
            for k in 0..<12 {
                let end = info[c].clip.duration
                let a = end * Double(k) / 14
                let z = min(end, a + 0.4 + Double(k % 5))
                let t = b.piece(c, a, z, speed: v)
                let len = t.len / t.speed * Renderer.fps
                count += 1
                rule(
                    t.a >= 0 && t.a + t.len <= end + 1e-6 && t.speed == v && abs(len - len.rounded()) < 1e-6
                        && len >= min(9, (end / v * Renderer.fps).rounded(.down)),
                    "piece of clip \(c) at \(v): \(t.a) \(t.len)")
                let want = (z - a) * max(1, v)
                let g = b.grow(c, a, z, to: want, least: v)
                let bad = info[c].frames.contains {
                    $0.bad && $0.t > g.0 + 0.1 && $0.t < g.1 - 0.1 && !($0.t >= a - 0.1 && $0.t <= z + 0.1)
                }
                rule(
                    g.0 >= -1e-9 && g.1 <= end + 1e-9 && g.1 - g.0 <= want + 1e-6
                        && (g.0 <= a + 1e-6 && g.1 >= z - 1e-6 || g.1 - g.0 >= want - 1e-6),
                    "growing clip \(c) from \(a)-\(z) to \(g)")
                if bad {
                    rule(
                        g.1 - g.0 <= max(v, z - a) + 0.2 || g.1 - g.0 >= end - 1e-6,
                        "a longer piece runs into bad footage: clip \(c) at \(v), \(a)-\(z) to \(g)")
                }
            }
        }
    }
    print("ok     \(count) pieces of \(info.count) clips")
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for c in info.indices where only?.contains(where: { info[c].clip.url.lastPathComponent.contains($0) }) ?? true {
        for v in rates ?? b.speeds(c) where b.speeds(c).contains(v) {
            let i = info[c]
            let name = i.clip.url.deletingPathExtension().lastPathComponent
            let mid = i.moments.max { $0.power < $1.power }?.t ?? i.clip.duration / 2
            let t = b.piece(c, max(0, mid - v), min(i.clip.duration, max(0, mid - v) + 2 * v), speed: v)
            let n = (t.len / v * Renderer.fps).rounded()
            let shot = b.shot(t, from: 0, to: n / Renderer.fps)
            let sound = out.appendingPathComponent("arrowcut-speed.caf")
            let film = out.appendingPathComponent("\(name) \(v).mp4")
            try? FileManager.default.removeItem(at: film)
            try PCM(count: Int(n / Renderer.fps * PCM.rate)).write(sound)
            let t0 = Date()
            try await Renderer.film(
                [shot], info, Grader(.natural, 0), audio: sound,
                targets: [Target(url: film, width: 1920, height: 1080)], titles: Settings(), fadeOut: 0.01
            ) { _, _, _ in }
            let took = Date().timeIntervalSince(t0)
            // How much changes from one picture to the next.
            let a = AVURLAsset(url: film)
            let r = try AVAssetReader(asset: a)
            let o = AVAssetReaderTrackOutput(
                track: try await a.loadTracks(withMediaType: .video)[0],
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
            r.add(o)
            r.startReading()
            var was: [Float] = []
            var change: [Float] = []
            var frames = 0.0
            while let x = o.copyNextSampleBuffer() {
                guard let p = CMSampleBufferGetImageBuffer(x) else { continue }
                frames += 1
                var small = [UInt8](repeating: 0, count: 480 * 270)
                let i = CIImage(cvPixelBuffer: p)
                Grader.context.render(
                    i.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25)), toBitmap: &small, rowBytes: 480,
                    bounds: CGRect(x: 0, y: 0, width: 480, height: 270), format: .R8, colorSpace: nil)
                let now = small.map(Float.init)
                if !was.isEmpty { change.append(zip(now, was).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(now.count)) }
                was = now
            }
            let usual = change.dropLast().sorted()[change.count * 3 / 4 - 1]
            let twice =
                change.indices.dropLast().filter { k in
                    change[k] < 0.15 * change[max(0, k - 4)...min(change.count - 2, k + 4)].max()!
                }.count * 100 / change.count  // much less than just before and after
            rule(frames == n, "\(name) at \(v): \(frames) pictures instead of \(n)")
            if v < 1 { rule(twice < 15, "\(name) at \(v): \(twice) % of the pictures are shown twice") }
            print(
                String(
                    format:
                        "       %@ %@ %.0f fps %.0fx%.0f: %.1f s made in %.1f s, usual change %.2f, %d%% hardly change",
                    name, Pace.sign(v), i.clip.fps, i.clip.size.width, i.clip.size.height, n / Renderer.fps, took,
                    usual, twice))
        }
    }
    print(wrong == 0 ? "ok     every speed" : "FAILED \(wrong)")
    return wrong
}

/// Every release in a folder: when it is, how sure that is, and the frames around it to judge it by eye.
@MainActor func drawReleases(_ dir: URL, seen: URL?, out: URL) async throws {
    let clips = try await Analyzer.scan(dir).clips
    var s = Settings()
    s.length = 20
    s.template = .natural
    let known = seen.flatMap { try? Data(contentsOf: $0) }.flatMap {
        try? PropertyListDecoder().decode(Footage.self, from: $0)
    }?.draft(for: clips)
    let info = try await Pipeline.prepare(clips, s, known: known) { _ in }.info
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let cols = 10
    var rows: [[CGImage]] = []
    var names: [String] = []
    var n = 0
    let t0 = Date()
    var spent = 0.0
    func page() {
        guard let f = rows.first?.first else { return }
        let w = 190
        let h = 190 * f.height / f.width
        let bar = 16
        let c = CGContext(
            data: nil, width: cols * w, height: rows.count * (h + bar), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (y, r) in rows.enumerated() {
            let top = c.height - (y + 1) * (h + bar)
            for (x, im) in r.enumerated() {
                let k = min(Double(w) / Double(im.width), Double(h) / Double(im.height))
                let iw = Double(im.width) * k
                let ih = Double(im.height) * k
                c.draw(im, in: CGRect(x: Double(x * w) + (Double(w) - iw) / 2, y: Double(top), width: iw, height: ih))
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (names[y] as NSString).draw(
                at: NSPoint(x: 4, y: top + h + 1),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white])
        }
        if let im = c.makeImage() {
            n += 1
            Analyzer.writeJPEG(im, out.appendingPathComponent("releases-\(n).jpg"), quality: 0.85)
        }
        rows = []
        names = []
    }
    // All of them are searched at once, a few at a time; the pictures are of the first three of each clip.
    let all = info.flatMap { c in
        c.moments.filter { $0.kind == .aim }.enumerated().map { (c.clip, $0.element, $0.offset) }
    }
    var found = [Release.Found?](repeating: nil, count: all.count)
    await withTaskGroup(of: (Int, Release.Found?).self) { g in
        var next = 0
        func more() {
            if next < all.count {
                let k = next
                let x = all[k]
                next += 1
                g.addTask { (k, await Release.find(x.0, near: x.1.t)) }
            }
        }
        for _ in 0..<5 { more() }
        for await (k, r) in g {
            found[k] = r
            more()
        }
    }
    spent = Date().timeIntervalSince(t0)
    for (x, r) in zip(all, found) {
        let (clip, m, nth) = x
        guard let r else {
            print("-      ", clip.url.lastPathComponent, m.t)
            continue
        }
        let told = String(
            format: "%@ aim %.2f %+.3f sure %.1f eye %.1f ear %.1f", clip.url.lastPathComponent, m.t, r.t - m.t, r.sure,
            r.eye, r.ear)
        print(told)
        guard nth < 3 else { continue }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.maximumSize = CGSize(width: 420, height: 420)
        // The sixth picture is the one that was found.
        var row: [CGImage] = []
        for d in -5..<5 {
            let t = clamp(r.t + Double(d) * (abs(d) > 3 ? 2 : 1) / 30 + 0.017, 0, clip.duration - 0.05)
            if let im = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 60000)).image { row.append(im) }
        }
        rows.append(row)
        names.append(told)
        if rows.count == 6 { page() }
    }
    page()
    print(String(format: "%.1f s to find them, %.1f s with drawing", spent, Date().timeIntervalSince(t0)))
}

/// The curve of a shot that slows down for a moment, and what happens to such shots when the film is rearranged.
@MainActor func checkBends(_ dir: URL, seen: URL?) async throws {
    var n = 0
    var bad = 0
    func say(_ ok: Bool, _ t: String) {
        n += 1
        if !ok {
            bad += 1
            if bad < 25 { print("WRONG", t) }
        }
    }
    var last = -9.0
    for i in -400...400 {
        let x = Double(i) / 200
        let f = Bend.film(x)
        say(abs(Bend.source(f) - x) < 1e-6, "back from \(x)")
        say(f > last, "forward at \(x)")
        last = f
        let v = (Bend.film(x + 1e-5) - Bend.film(x - 1e-5)) / 2e-5
        say(abs(1 / v - Bend.speed(x)) < 1e-3, "speed at \(x)")
    }
    print(
        String(
            format: "a second of footage lasts %.2f s, slowest %.2f", Bend.film(0.5) - Bend.film(-0.5), Bend.speed(0)))
    let clips = try await Analyzer.scan(dir).clips
    let known = seen.flatMap { try? Data(contentsOf: $0) }.flatMap {
        try? PropertyListDecoder().decode(Footage.self, from: $0)
    }?.draft(for: clips)
    var info = try await Pipeline.prepare(
        clips,
        {
            var s = Settings()
            s.length = 20
            s.template = .vlog
            return s
        }(), known: known
    ) { _ in }.info
    let t0 = Date()
    _ = try await Release.look(&info) { _ in }
    print(
        String(
            format: "%.1f s to find %d releases in %d draws", Date().timeIntervalSince(t0),
            info.flatMap(\.moments).filter { $0.hit != nil }.count,
            info.flatMap(\.moments).filter { $0.kind == .aim }.count))
    for t in [Template.epic, .natural, .fast, .slow] {
        for len in [20.0, 45, 60] {
            var s = Settings()
            s.template = t
            s.length = len
            var plain = s
            plain.release = false
            let d = Draft(info: info)
            let a = try await Pipeline.prepare(clips, plain, known: d) { _ in }.board!
            let b = try await Pipeline.prepare(clips, s, known: d) { _ in }.board!
            let bent = b.slots.indices.filter { b.slots[$0].take.hit != nil }
            if a.cuts != b.cuts || a.drop != b.drop {
                print(
                    "DIFFERENT \(t) \(len): cuts \(a.cuts.count) and \(b.cuts.count), \(a.cuts.last!) and \(b.cuts.last!), drop \(a.drop ?? -1) and \(b.drop ?? -1), beats \(a.score.beats.count) and \(b.score.beats.count), parts \(a.score.parts.map { [$0.from, $0.to] }) and \(b.score.parts.map { [$0.from, $0.to] })"
                )
                if let i = zip(a.cuts, b.cuts).enumerated().first(where: { $0.element.0 != $0.element.1 }) {
                    print("   first at cut \(i.offset): \(i.element)")
                }
                if let i = zip(a.score.beats, b.score.beats).enumerated().first(where: { $0.element.0 != $0.element.1 })
                {
                    print("   first at beat \(i.offset): \(i.element)")
                }
            }
            say(a.cuts == b.cuts && a.drop == b.drop, "\(t) \(len) same cuts")
            say(
                a.slots.indices.allSatisfy { i in
                    let x = a.slots[i].take
                    let y = b.slots[i].take
                    return y.hit == nil
                        ? x == y : y.clip == x.clip && y.a >= x.a - 0.001 && y.a + y.len <= x.a + x.len + 0.001
                }, "\(t) \(len) same footage")
            print(
                t, Int(len), "s:",
                bent.map { i in
                    let x = b.slots[i].take
                    let f = b.cuts[i] + x.film(at: x.hit!)
                    return String(
                        format: "shot %d of %d%@, %@ at %.2f, %.1f s, release at %.2f%@", i + 1, b.slots.count,
                        i == b.drop ? " (drop)" : "", info[x.clip].clip.url.lastPathComponent, x.hit!, x.lasts, f,
                        b.score.beats.contains { abs($0.t - f) < 0.02 } ? " on a beat" : "")
                }.joined(separator: "; "))
            // Rearranged at random, everything still has to fit.
            var g = Seed(UInt64(len) + 7)
            var w = b
            func check(_ what: String) {
                for (i, x) in w.slots.enumerated() {
                    let t = x.take
                    let on = w.cuts[i + 1] - w.cuts[i]
                    let c = info[t.clip].clip.duration
                    say(
                        abs(t.lasts - on) < 0.002 && abs(t.len / t.speed - on) < 0.002,
                        "\(what): shot \(i + 1) lasts \(t.lasts), not \(on)")
                    say(t.a >= -0.001 && t.a + t.len <= c + 0.001, "\(what): shot \(i + 1) leaves its clip")
                    if let h = t.hit {
                        say(h > t.a && h < t.a + t.len, "\(what): the moment left shot \(i + 1)")
                        say(w.shot(i).hit == h, "\(what): shot")
                    }
                }
                say(w.repeats == nil || w.slots.contains(where: \.exact), "\(what): something twice")
                say(w.state.sound(info), "\(what): can't be saved")
                let back = try? JSONDecoder().decode(Board.State.self, from: JSONEncoder().encode(w.state))
                say(back == w.state, "\(what): saved differently")
            }
            check("new")
            for _ in 0..<14 {
                let i = Int.random(in: 0..<w.slots.count, using: &g)
                let j = Int.random(in: 0..<w.slots.count, using: &g)
                switch Int.random(in: 0..<7, using: &g) {
                case 0, 1:
                    w.move(i, to: j)
                    check("move")
                case 2:
                    w.remove(i)
                    check("remove")
                case 3:
                    w.swap(i)
                    check("swap")
                case 4:
                    w.land(i)
                    check("land")
                case 5:
                    let c = Int.random(in: 0..<info.count, using: &g)
                    let x = Double.random(in: 0.5..<max(0.6, info[c].clip.duration - 1), using: &g)
                    let p = w.piece(c, x - 0.45, x + 0.55, hit: x)
                    w.insert(p, at: i)
                    check("insert")
                default:
                    let t = w.slots[i].take
                    w.trim(i, to: w.piece(t.clip, t.a + 0.1, t.a + t.len, hit: t.a + t.len * 0.6))
                    check("trim")
                }
            }
        }
    }
    print(n, "checks,", bad, "wrong")
}

/// Draws titles and end cards in every style, in Latin and Arabic, over a frame of a clip.
@MainActor func drawTitles(_ clip: URL, logo: URL?, out: URL) async throws {
    let still = try await Analyzer.frame(AVURLAsset(url: clip), 2, 1920)
    let g = Grader(.desert, 0.85)
    let texts = [
        ("The Archer", "Sam Rider", "+1 555 0100"),
        ("From the First Arrow to the Gallop", "Desert Horseback Archery Club", "youtube.com/@desertarchery"),
        ("فارس الصحراء", "سامي الفارس", "نادي الرماية من على ظهر الخيل"),
    ]
    var cells: [CGImage] = []
    for t in Template.allCases {
        for (k, x) in texts.enumerated() {
            for tall in [false, true] {
                var s = Settings()
                s.template = t
                s.title = x.0
                s.name = x.1
                s.line = x.2
                s.ending = true
                s.logo = k == 1 ? nil : logo
                let w = tall ? 540 : 960
                let h = tall ? 960 : 540
                let back = g.apply(
                    Renderer.reframe(CIImage(cgImage: still), w, h, center: CGPoint(x: 0.5, y: 0.5), zoom: 1), gamma: 1)
                guard let l = Titles(s, end: 20, width: w, height: h) else {
                    print("WRONG nothing drawn")
                    continue
                }
                for at in [2.0, 18.4] {
                    if let im = Grader.context.createCGImage(
                        l.over(back, at: at), from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
                        colorSpace: Grader.space)
                    {
                        cells.append(im)
                    }
                }
            }
        }
    }
    let per = 12
    let ch = 190
    var rows: [[CGImage]] = []
    for i in stride(from: 0, to: cells.count, by: per) { rows.append(Array(cells[i..<min(i + per, cells.count)])) }
    let cw = rows[0].map { $0.width * ch / $0.height }
    let c = CGContext(
        data: nil, width: cw.reduce(0, +) + per * 4, height: rows.count * (ch + 4), bitsPerComponent: 8, bytesPerRow: 0,
        space: Grader.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (r, row) in rows.enumerated() {
        var x = 0
        for (k, im) in row.enumerated() {
            c.draw(im, in: CGRect(x: x, y: c.height - (r + 1) * (ch + 4), width: cw[k], height: ch))
            x += cw[k] + 4
        }
    }
    if let im = c.makeImage() { Analyzer.writeJPEG(im, out, quality: 0.9) }
    print(cells.count, "drawn")
}
