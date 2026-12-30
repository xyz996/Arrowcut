import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Vision blocks its thread and waits on others, so it gets its own few threads.
/// On Swift's shared pool, a large folder would leave every thread waiting on another.
enum Eyes {
    static let alone = NSLock()
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()
    static func look<T>(_ f: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in
            queue.addOperation {
                let v = autoreleasepool { f() }
                c.resume(returning: v)
            }
        }
    }
}

enum Analyzer {
    static let types: Set<String> = ["mp4", "mov", "m4v"]

    /// Every video under the folder, leaving out earlier results.
    static func scan(_ folder: URL) async throws -> (clips: [Clip], bad: [String]) {
        let en = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var urls: [URL] = []
        while let u = en?.nextObject() as? URL {
            if u.lastPathComponent.lowercased() == "output", u.hasDirectoryPath {
                en?.skipDescendants()
                continue
            }
            if types.contains(u.pathExtension.lowercased()) { urls.append(u) }
        }
        urls.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let list = urls
        let found = await withTaskGroup(of: Clip?.self) { g in
            var r: [Clip] = []
            var it = list.enumerated().makeIterator()
            func go() {
                if let (i, u) = it.next() {
                    g.addTask {
                        guard var c = try? await load(u, i) else { return nil }
                        c.tag = tag(c, in: folder)
                        return c
                    }
                }
            }
            for _ in 0..<4 { go() }
            while let c = await g.next() {
                if let c { r.append(c) }
                go()
            }
            return r
        }
        let ok = Set(found.map(\.url))
        return (found.sorted { $0.id < $1.id }, list.filter { !ok.contains($0) }.map(\.lastPathComponent))
    }

    private static func tag(_ c: Clip, in folder: URL) -> Tag {
        let a = c.url.resolvingSymlinksInPath().pathComponents
        let b = folder.resolvingSymlinksInPath().pathComponents
        return Tag(
            path: a.starts(with: b) ? a.dropFirst(b.count).joined(separator: "/") : c.url.lastPathComponent,
            size: (try? c.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0, duration: c.duration)
    }

    static func load(_ url: URL, _ id: Int) async throws -> Clip? {
        let a = AVURLAsset(url: url)
        guard let v = try await a.loadTracks(withMediaType: .video).first else { return nil }
        let (size, tr, fps, fm) = try await v.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
        let d = try await a.load(.duration).seconds
        guard d > 0.5 else { return nil }
        let r = CGRect(origin: .zero, size: size).applying(tr)
        let hdr = fm.first.map { v.hasMediaCharacteristic(.containsHDRVideo) && $0.mediaType == .video } ?? false
        var c = Clip(
            id: id, url: url, duration: d, fps: Double(fps), size: CGSize(width: abs(r.width), height: abs(r.height)),
            transform: tr, hasAudio: try await !a.loadTracks(withMediaType: .audio).isEmpty, isHDR: hdr)
        c.made = try? await a.load(.creationDate)?.load(.dateValue)
        // Best-looking of three moments becomes the thumbnail.
        for p in [0.25, 0.5, 0.75] {
            guard let im = try? await frame(a, d * p, 640) else { continue }
            let s: Float = await Eyes.look {
                let q = VNCalculateImageAestheticsScoresRequest()
                let h = VNDetectHumanRectanglesRequest()
                try? VNImageRequestHandler(cgImage: im).perform([q, h])
                return (q.results?.first?.overallScore ?? 0)
                    + Float(min(0.4, (h.results?.first?.boundingBox.height ?? 0))) + 1
            }
            if s > c.thumbScore {
                c.thumb = im
                c.thumbScore = s
                c.thumbTime = d * p
            }
        }
        return c
    }

    static func frame(_ a: AVAsset, _ t: Double, _ px: CGFloat, exact: Bool = false) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: a)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: px, height: px)
        if exact {
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
        }
        return try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    /// Four looks a second for what is happening, two a second for how it looks.
    static func analyze(_ clip: Clip, seen: @Sendable (CGImage, Double) -> Void) async throws -> ClipInfo {
        let a = AVURLAsset(url: clip.url)
        let g = AVAssetImageGenerator(asset: a)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 640, height: 640)
        let tol = CMTime(seconds: 0.05, preferredTimescale: 600)
        g.requestedTimeToleranceBefore = tol
        g.requestedTimeToleranceAfter = tol
        let step = max(0.25, clip.duration / 21600)
        let times = stride(from: 0.05, to: clip.duration - 0.05, by: step).map {
            CMTime(seconds: $0, preferredTimescale: 600)
        }
        var out: [FrameInfo] = []
        var last: [Float]?
        var looks: FrameInfo?
        var k = 0
        for await r in g.images(for: times) {
            try Task.checkCancellation()
            guard let im = try? r.image else { continue }
            let t = r.requestedTime.seconds
            let full = k % 2 == 0
            let before = last
            let held = looks
            let prior = out.last
            let empty = !out.suffix(6).contains { $0.body != nil }
            let (info, px) = await Eyes.look { inspect(im, t, before, full ? nil : held, prior, empty) }
            if full {
                last = px
                looks = info
            }
            out.append(info)
            k += 1
            if k % 15 == 1 { seen(im, t / clip.duration) }
        }
        guard !out.isEmpty else { throw AppError("Couldn't read any frames from \(clip.url.lastPathComponent).") }
        if out.count > 3 { for i in 0..<3 where out[i].motion == 0 { out[i].motion = out[3].motion } }
        let moments = Action.read(&out)
        score(&out, clip, moments)
        let l = mean(out.map(\.luma))
        let gamma = clamp(log(0.46) / log(Double(clamp(l, 0.08, 0.9))), 0.84, 1.16)
        return ClipInfo(
            clip: clip, frames: out, gamma: gamma, labels: typical(out), moments: moments, riding: Action.isRiding(out))
    }

    /// Clips filmed the same way are judged the same way, even where one alone gives too little away.
    static func compare(_ info: inout [ClipInfo]) {
        func look(_ c: ClipInfo) -> [Float] {
            var sum = [Float](repeating: 0, count: c.frames.first?.print.count ?? 0)
            let clear = c.frames.filter { $0.sky > 0.5 && !$0.print.isEmpty }
            for f in clear { for i in sum.indices { sum[i] += f.print[i] / Float(clear.count) } }
            return sum
        }
        let known = info.filter { Action.isRiding($0.frames) }.map(look)
        for i in info.indices where !Action.isRiding(info[i].frames) && Action.few(info[i].frames) {
            let me = look(info[i])
            guard known.contains(where: { dist($0, me) < 0.4 }) else { continue }
            info[i].riding = true
            info[i].moments = Action.read(&info[i].frames, riding: true)
            score(&info[i].frames, info[i].clip, info[i].moments)
        }
    }

    /// How strongly each thing shows in the quarter of the clip where it is clearest.
    private static func typical(_ f: [FrameInfo]) -> [(String, Float)] {
        let n = max(1, f.count / 4)
        var seen: [String: [Float]] = [:]
        for x in f { for (k, v) in x.labels { seen[k, default: []].append(v) } }
        var out: [(String, Float)] = []
        for (k, v) in seen {
            let top: Float = v.sorted(by: >).prefix(n).reduce(0, +)
            out.append((k, top / Float(n)))
        }
        return out.sorted { $0.1 > $1.1 }
    }

    /// `held` is the last full look; frames in between reuse its slower readings.
    /// The joints are read every time while somebody is in the picture.
    private static func inspect(
        _ im: CGImage, _ t: Double, _ last: [Float]?, _ held: FrameInfo?, _ prior: FrameInfo?, _ empty: Bool
    ) -> (FrameInfo, [Float]) {
        let cl = VNClassifyImageRequest()
        let po = VNDetectHumanBodyPoseRequest()
        let h = VNImageRequestHandler(cgImage: im)
        let ae = VNCalculateImageAestheticsScoresRequest()
        let hu = VNDetectHumanRectanglesRequest()
        let fp = VNGenerateImageFeaturePrintRequest()
        let sa = VNGenerateAttentionBasedSaliencyImageRequest()
        hu.upperBodyOnly = true
        // Beauty changes slowly, and the eye-catching spot only matters when there is nobody to follow.
        var ask: [VNRequest] = held == nil ? [cl, hu, fp] : []
        if held == nil, empty { ask.append(sa) }
        if held == nil, prior == nil || Int(t) != Int(prior!.t) { ask.append(ae) }
        if !ask.isEmpty { try? h.perform(ask) }
        // Read at the same time as another, a pose can come back empty or shifted. One at a time it is exact.
        if held == nil || !empty { Eyes.alone.withLock { try? h.perform([po]) } }
        var labels = held?.labels ?? [:]
        cl.results?.forEach { if $0.confidence > 0.3 { labels[$0.identifier] = $0.confidence } }
        let body = Body.read(po.results, aspect: Double(im.width) / Double(im.height))
        let px = gray(im)
        var info: FrameInfo
        if let held {
            info = held
            info.t = t
            // Follow the person between full looks by how far the neck has moved.
            if let p = held.person, let a = held.body?.neck, let b = body?.neck, Body.gap(a, b)! < 0.3 {
                info.person = p.offsetBy(dx: (b.x - a.x) * Double(im.height) / Double(im.width), dy: b.y - a.y)
            }
        } else {
            var m: Float = 0
            if let l = last {
                var d: Float = 0
                for i in px.indices { d += abs(px[i] - l[i]) }
                m = d / Float(px.count)
            }
            let person = hu.results?.filter { $0.confidence > 0.5 }.map(\.boundingBox).max {
                (a: CGRect, b: CGRect) -> Bool in a.width * a.height < b.width * b.height
            }
            let sal = sa.results?.first?.salientObjects?.max { $0.confidence < $1.confidence }?.boundingBox
            let b = ae.results?.first
            var beauty: Float = b?.overallScore ?? prior?.beauty ?? 0
            if b?.isUtility == true { beauty -= 0.5 }
            var focus = CGPoint(x: 0.5, y: 0.5)
            if let sal { focus = CGPoint(x: sal.midX, y: sal.midY) }
            info = FrameInfo(
                t: t, labels: labels, beauty: beauty, person: person, focus: focus,
                sharp: 0, motion: m, luma: 0, sky: 0, print: floats(fp.results?.first))
        }
        info.sharp = sharpness(px)
        info.luma = mean(px)
        info.shade = px.sorted()[px.count * 35 / 100]
        info.sky = labels["sky"] ?? 0
        info.body = body
        info.near = false
        // Only worth asking what is close when there is open sky and nobody in the picture.
        if body == nil, info.sky > 0.6, (labels["people"] ?? 0) < 0.3, (labels["horse"] ?? 0) == 0 {
            if let held {
                info.near = held.near
            } else {
                let fg = VNGenerateForegroundInstanceMaskRequest()
                try? h.perform([fg])
                info.near = Action.near(fg.results?.first)
            }
        }
        return (info, px)
    }

    private static func score(_ f: inout [FrameInfo], _ c: Clip, _ moments: [Moment]) {
        let mm = max(0.02, f.map(\.motion).sorted()[Int(Double(f.count - 1) * 0.92)])
        let sm = max(0.001, f.map(\.sharp).max() ?? 1)
        for i in f.indices {
            let x = f[i]
            var s = x.beauty * 0.9 + 0.3 * min(1, x.motion / mm) + 0.25 * (x.sharp / sm)
            let tall = x.person.map { Float($0.height) } ?? 0
            let horse = (x.labels["horse"] ?? 0) > 0.5
            if x.bad {
                s -= 1.2
            } else if tall >= 0.25 || (tall > 0 && horse) {
                s += 0.45 + 0.35 * min(0.6, tall)
            } else if x.near {
                s += 0.4
            } else if tall > 0 {
                s += 0.1
            }
            if x.luma < 0.12 || x.luma > 0.9 { s -= 0.4 }
            // Reaching for the record button, unless something is already going on
            if c.duration > 8, x.t < 1.5 || x.t > c.duration - 2,
                !moments.contains(where: { x.t > $0.from - 1 && x.t < $0.to + 0.5 })
            {
                s -= 0.6
            }
            f[i].score = s
        }
    }

    // MARK: small helpers
    private static let gw = 64, gh = 64
    private static func gray(_ im: CGImage) -> [Float] {
        var b = [UInt8](repeating: 0, count: gw * gh)
        let c = CGContext(
            data: &b, width: gw, height: gh, bitsPerComponent: 8, bytesPerRow: gw,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        c?.interpolationQuality = .medium
        c?.draw(im, in: CGRect(x: 0, y: 0, width: gw, height: gh))
        return b.map { Float($0) / 255 }
    }
    private static func sharpness(_ p: [Float]) -> Float {
        var s: Float = 0
        for y in 1..<gh - 1 {
            for x in 1..<gw - 1 {
                let i = y * gw + x
                let side: Float = p[i - 1] + p[i + 1] + p[i - gw] + p[i + gw]
                s += abs(4 * p[i] - side)
            }
        }
        return s / Float(gw * gh)
    }
    static func mean(_ v: [Float]) -> Float { v.isEmpty ? 0 : v.reduce(0, +) / Float(v.count) }
    private static func floats(_ o: VNFeaturePrintObservation?) -> [Float] {
        guard let o, o.elementType == .float else { return [] }
        return o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
    static func writeJPEG(_ im: CGImage, _ url: URL, quality: Double = 0.9) {
        try? jpeg(im, quality: quality)?.write(to: url)
    }
    static func jpeg(_ im: CGImage, quality: Double) -> Data? {
        let m = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(m, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(d, im, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(d) ? m as Data : nil
    }
}
