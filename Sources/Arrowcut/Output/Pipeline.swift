import AVFoundation
import CoreImage

enum Stage: Int, CaseIterable, Sendable {
    case look, music, cut, render, clips, publish
    var title: String {
        switch self {
        case .look: "Watching your footage"
        case .music: "Reading the music"
        case .cut: "Choosing the shots"
        case .render: "Editing and coloring"
        case .clips: "Saving your clips"
        case .publish: "Writing the publishing files"
        }
    }
}
struct Update: Sendable {
    var stage: Stage
    var part: Double
    var detail: String
    var image: CGImage? = nil
}
struct Output: Sendable {
    var folder: URL
    var films: [URL]
    var docs: [URL]
    var clips: Int
    var titles: [String]
    var body: String
    var warnings: [String]
}

/// Everything known after watching the footage, before anything is written to disk.
struct Draft: Sendable {
    var info: [ClipInfo]
    var failed: [Clip] = []  // clips that couldn't be watched
    var note: String?, board: Board?
    var heard = false  // clips were listened to just now
    // A storyboard that goes on where it stopped has these too.
    var at = 0, past: [Step] = [], edited = false, news: String?
    var warnings: [String] { failed.map { "Skipped \($0.url.lastPathComponent): it couldn't be read." } }
    /// The clips that still have to be watched.
    func fresh(_ clips: [Clip]) -> [Clip] {
        let known = Set(info.map(\.clip.id) + failed.map(\.id))
        return clips.filter { !known.contains($0.id) }
    }
}
/// The storyboard at one moment, and the shot that was selected.
struct Step: Codable, Equatable, Sendable { var film: Board.State, at: Int }

enum Pipeline {
    /// `watched`: the footage was already looked at for an earlier video. `chosen`: so were the shots.
    static func stages(_ s: Settings, watched: Bool = false, chosen: Bool = false) -> [Stage] {
        Stage.allCases.filter {
            switch $0 {
            case .look: !watched
            case .music: s.makesFilm && s.usesMusic
            case .cut: s.makesFilm && !chosen
            case .render: s.makesFilm
            case .clips: s.namedCopies || s.coloredClips
            case .publish: s.youtube
            }
        }
    }

    static func run(_ clips: [Clip], in root: URL, _ s: Settings, tell: @escaping @Sendable (Update) -> Void)
        async throws -> Output
    {
        try await make(try await prepare(clips, s, tell: tell), in: root, s, tell: tell)
    }

    /// Watches the footage and chooses the shots, or goes on with a saved storyboard.
    static func prepare(
        _ clips: [Clip], _ s: Settings, known: Draft? = nil, saved: Saved? = nil,
        tell: @escaping @Sendable (Update) -> Void
    ) async throws -> Draft {
        var draft = Draft(info: known?.info ?? [], failed: known?.failed ?? [])
        let new = draft.fresh(clips)
        if !new.isEmpty { try await watch(new, &draft, tell) }
        if s.makesFilm, s.template == .vlog {
            draft.heard = try await Voice.listen(&draft.info) { p, n in
                tell(Update(stage: .cut, part: p * 0.6, detail: "Listening for voices in \(n)"))
            }
        }
        // A saved storyboard has its shots already; looking for arrows in it can wait until one is wanted.
        if s.makesFilm, saved == nil, s.release, s.template.slows,
            try await Release.look(
                &draft.info,
                tell: { p in tell(Update(stage: .cut, part: p * 0.15, detail: "Finding the moment each arrow leaves")) }
            )
        {
            draft.heard = true
        }
        if s.makesFilm {
            if let saved { try await resume(&draft, saved, s, tell) } else { try await choose(&draft, s, tell) }
        }
        return draft
    }

    /// Brings a saved storyboard back, even if clips were added, renamed or taken away since.
    private static func resume(
        _ draft: inout Draft, _ x: Saved, _ s: Settings, _ tell: @escaping @Sendable (Update) -> Void
    ) async throws {
        let info = draft.info
        var score = Score.silent
        if let base = x.music {
            let name = s.customMusic?.lastPathComponent ?? s.template.track?.title ?? ""
            tell(Update(stage: .music, part: 0.1, detail: name))
            let reel = try await Music.reel(s, atLeast: base.end - 0.5)
            guard abs(reel.end - base.end) < 0.5 else {
                throw AppError(
                    "“\(name)” isn't the music this storyboard was made with. Put that back, or press Start Over.")
            }
            score = Score(reel, base)
        }
        let map = Tag.match(x.clips, info.map(\.tag))
        func fit(_ f: Board.State) -> Board.State? {
            var f = f.following(map)
            f.adjust(to: info)
            return f.sound(info) ? f : nil
        }
        guard let now = fit(x.now.film) else {
            throw AppError("The saved storyboard is damaged. Press Start Over to make a new one.")
        }
        draft.board = Board(info, s, now, score: score)
        draft.at = clamp(x.now.at, 0, now.slots.count - 1)
        draft.note = x.note
        draft.edited = x.edited
        // Steps back to shots that are gone would show something else than they did.
        draft.past = x.past.compactMap { p in
            fit(p.film).flatMap { $0.gone > 0 ? nil : Step(film: $0, at: clamp(p.at, 0, $0.slots.count - 1)) }
        }
        if now.gone > 0 { draft.past = [] }
        let lost = x.clips.indices.filter { map[$0] == nil }.count
        let came = info.count - map.count
        func many(_ n: Int, _ w: String) -> String { n == 1 ? "1 \(w)" : "\(n) \(w)s" }
        draft.news =
            lost > 0
            ? "\(many(lost, "clip")) \(lost == 1 ? "is" : "are") gone from the folder"
                + (now.gone > 0
                    ? ", so \(many(now.gone, "shot")) \(now.gone == 1 ? "was" : "were") replaced."
                    : ". The film didn't use \(lost == 1 ? "it" : "them").")
            : came > 0
                ? "\(many(came, "new clip")) since last time. \(came == 1 ? "It's" : "They're") in All Clips." : nil
    }

    /// Makes the files. If anything goes wrong or it is stopped, nothing is left behind.
    static func make(_ d: Draft, in root: URL, _ s: Settings, tell: @escaping @Sendable (Update) -> Void) async throws
        -> Output
    {
        let fm = FileManager.default
        if s.makesFilm, let long = d.board?.cuts.last { try check(long, root, s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let base = root.appendingPathComponent("output")
        var dir = base.appendingPathComponent(f.string(from: Date()))
        var k = 2
        while fm.fileExists(atPath: dir.path) {
            dir = base.appendingPathComponent(f.string(from: Date()) + " (\(k))")
            k += 1
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do { return try await work(d, dir, s, tell) } catch {
            try? fm.removeItem(at: dir)
            if (try? fm.contentsOfDirectory(atPath: base.path))?.isEmpty == true { try? fm.removeItem(at: base) }
            throw error
        }
    }

    /// Says so before a long film is made for nothing: it needs room beside the footage, and its sound on this Mac.
    private static func check(_ long: Double, _ root: URL, _ s: Settings) throws {
        func free(_ u: URL) -> Double? {
            let v = try? u.resourceValues(forKeys: [
                .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
            ])
            let n = max(
                Double(v?.volumeAvailableCapacityForImportantUsage ?? 0), Double(v?.volumeAvailableCapacity ?? 0))
            return n > 0 ? n : nil
        }
        let film = Renderer.size(long, s) + 100e6
        let sound = long * 1.2e6 + 100e6
        if let n = free(root), n < film {
            throw AppError(
                "There isn't enough room for this video: it needs about \(bytes(film)), and the disk with your footage has \(bytes(n)) left. Free some space or make it shorter."
            )
        }
        if let n = free(FileManager.default.temporaryDirectory), n < sound {
            throw AppError(
                "There isn't enough room on this Mac's disk: mixing the sound needs about \(bytes(sound)), and there is \(bytes(n)) left."
            )
        }
    }

    private static func watch(_ clips: [Clip], _ draft: inout Draft, _ tell: @escaping @Sendable (Update) -> Void)
        async throws
    {
        let total = clips.map(\.duration).reduce(0, +)
        let meter = Meter()
        var info = draft.info
        var failed = draft.failed
        try await withThrowingTaskGroup(of: (Clip, ClipInfo?).self) { g in
            var it = clips.makeIterator()
            func go() -> Bool {
                guard let c = it.next() else { return false }
                g.addTask {
                    let r = try await soft {
                        try await Analyzer.analyze(c) { im, p in
                            tell(
                                Update(
                                    stage: .look, part: meter.set(c.id, p * c.duration) / total,
                                    detail: c.url.lastPathComponent, image: im))
                        }
                    }
                    _ = meter.set(c.id, c.duration)
                    return (c, r)
                }
                return true
            }
            for _ in 0..<5 { _ = go() }
            while let (c, r) = try await g.next() {
                if let r { info.append(r) } else { failed.append(c) }
                _ = go()
            }
        }
        guard !info.isEmpty else { throw AppError("None of the clips could be read.") }
        info.sort { $0.clip.id < $1.clip.id }
        Analyzer.compare(&info)
        Kit.nameClips(&info)
        draft.info = info
        draft.failed = failed.sorted { $0.id < $1.id }
    }

    /// Reads the music, places the cuts and fills them.
    private static func choose(_ draft: inout Draft, _ s: Settings, _ tell: @escaping @Sendable (Update) -> Void)
        async throws
    {
        let info = draft.info
        let footage = info.map(\.clip.duration).reduce(0, +)
        let name = s.customMusic?.lastPathComponent ?? s.template.track?.title ?? ""
        func fits(_ got: Double) {
            if got < min(s.length, footage) * 0.93 - 3 || s.length != Settings.all && got < s.length * 0.7 {
                let good = Vlog.good(info)
                draft.note =
                    got > good * 0.8
                    ? "There is \(timecode(good)) of good footage in \(timecode(footage)), so the film is \(timecode(got)) long."
                    : "The film is \(timecode(got)) long. Any longer, and it would show weak or repeated moments.\(good > got * 1.2 ? " As a vlog it can be up to \(timecode(good))." : "")"
            }
        }
        let found = info.map(\.moments.count).reduce(0, +)
        let detail =
            found == 1
            ? "1 key moment found" : found > 1 ? "\(found) key moments found" : "Picking the best-looking parts"
        if s.template == .vlog {
            // The footage decides how long it is, then the music is cut to that.
            tell(Update(stage: .cut, part: 0.7, detail: detail))
            var b = try Board(vlog: info, s, want: s.length)
            try Task.checkCancellation()
            if s.usesMusic { b.hear(try await Music.reel(s, atLeast: b.cuts.last! - 3)) }
            draft.board = b
            fits(b.cuts.last!)
            return
        }
        // Long films can only be as long as there is something good to show; short ones find enough nearly always.
        var want = min(s.length, max(6, footage * 0.9))
        if want > 60 { want = min(want, max(60, Vlog.good(info) * 0.9)) }
        var reel: Reel?
        var board: Board!
        for turn in 0..<8 {
            try Task.checkCancellation()
            var parts: [Part] = []
            var beats: [Beat] = []
            var score = Score.silent
            var len = want
            var loud: (Double, Double) -> Float = { _, _ in 0 }
            if s.usesMusic {
                if turn == 0 {
                    tell(Update(stage: .music, part: 0.1, detail: name))
                    reel = try await Music.reel(s, atLeast: want - 3)
                }
                let r = reel!
                parts = Music.fit(r, to: want)
                score = Score(r, parts)
                len = parts.map(\.length).reduce(0, +)
                if len <= Music.whole {
                    let music = score.pcm()
                    guard music.seconds > 5 else { throw AppError("That music file has no usable sound.") }
                    beats = Music.beats(music)
                    len = music.seconds
                    loud = { music.rms($0, $1) }
                } else {
                    beats = Score.beats(r, parts)
                    let x = score
                    loud = { x.rms($0, $1) }
                }
            }
            len = (len * Renderer.fps).rounded() / Renderer.fps
            tell(Update(stage: .cut, part: 0.2 + 0.1 * Double(turn), detail: detail))
            let cuts = Editor.cuts(s, beats: beats, total: len)
            let drop = s.usesMusic ? Editor.drop(cuts, loud, len) : nil
            let heard = s.naturalSound && info.contains { $0.clip.hasAudio }
            let b = Board(
                info, s, cuts: cuts, drop: drop,
                score: reel.map { Score($0, parts, beats: beats, cuts: cuts, drop: drop, heard: heard) } ?? .silent)
            board = b
            // Rather a shorter film than one that shows something twice, or something bad.
            if want <= 8 || b.repeats == nil && (want <= 60 || b.poor * 25 <= b.slots.count) { break }
            want = max(6, want * 0.88)
        }
        draft.board = board
        fits(board.cuts.last!)
    }

    private static func work(_ d: Draft, _ dir: URL, _ s: Settings, _ tell: @escaping @Sendable (Update) -> Void)
        async throws -> Output
    {
        let fm = FileManager.default
        let info = d.info
        var warnings = d.warnings + (d.note.map { [$0] } ?? [])
        let subject = Kit.project(info)
        let grader = Grader(s.look, s.strength)

        // The film
        let shots = d.board?.shots ?? []
        let dropAt = d.board.flatMap { b in b.drop.map { b.cuts[$0] } }
        var films: [URL] = []
        if s.makesFilm, let end = shots.last?.to {
            tell(Update(stage: .render, part: 0, detail: "Mixing the sound"))
            let wav = fm.temporaryDirectory.appendingPathComponent("arrowcut-\(UUID().uuidString).caf")
            defer { try? fm.removeItem(at: wav) }
            try await Mixer.write(shots, info, s, d.board?.score ?? .silent, to: wav) { p in
                tell(Update(stage: .render, part: p * 0.03, detail: "Mixing the sound"))
            }
            let stem = Kit.slug([s.name, subject, s.template.name].joined(separator: " "))
            let hd = s.fourK ? 2 : 1
            var targets: [Target] = []
            if s.landscape {
                targets.append(
                    Target(url: dir.appendingPathComponent("\(stem)_16x9.mp4"), width: 1920 * hd, height: 1080 * hd))
            }
            if s.vertical {
                targets.append(
                    Target(url: dir.appendingPathComponent("\(stem)_9x16.mp4"), width: 1080 * hd, height: 1920 * hd))
            }
            try await Renderer.film(
                shots, info, grader, audio: wav, targets: targets, titles: s, fadeOut: Renderer.fadeOut(s)
            ) { p, im, i in
                tell(
                    Update(
                        stage: .render, part: 0.03 + p * 0.97,
                        detail: "Shot \(i + 1) of \(shots.count), \(info[shots[i].clip].clip.url.lastPathComponent)",
                        image: im))
            }
            films = targets.map(\.url)
        }

        // Clips
        var made = 0
        if s.namedCopies || s.coloredClips {
            let out = dir.appendingPathComponent("clips")
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            for (i, c) in info.enumerated() {
                try Task.checkCancellation()
                let at = Double(i) / Double(info.count)
                let step = 1 / Double(info.count)
                tell(Update(stage: .clips, part: at, detail: c.name, image: c.clip.thumb))
                if s.namedCopies {
                    try fm.copyItem(
                        at: c.clip.url,
                        to: out.appendingPathComponent(c.name + "." + c.clip.url.pathExtension.lowercased()))
                    made += 1
                }
                if s.coloredClips {
                    let u = out.appendingPathComponent(c.name + "_colored.mp4")
                    if try await soft({
                        try await Renderer.colored(c, grader, to: u) { p in
                            tell(Update(stage: .clips, part: at + step * p, detail: c.name))
                        }
                    }) == nil {
                        try? fm.removeItem(at: u)
                        warnings.append("Couldn't color \(c.clip.url.lastPathComponent).")
                    } else {
                        made += 1
                    }
                }
            }
        }

        // Publishing files
        var docs: [URL] = []
        var titles: [String] = []
        var text = ""
        if s.youtube {
            tell(Update(stage: .publish, part: 0.2, detail: "Title, description and tags"))
            let copy = await Kit.copy(s, subject: subject, info: info, length: shots.last?.to ?? s.length)
            let songs = d.board?.score.songs ?? []
            titles = copy.titles
            text = copy.description + (Kit.credit(s, songs).map { "\n\n" + $0 } ?? "")
            let thumbs = s.makesFilm ? try await thumbnails(info, grader, dir.appendingPathComponent("thumbnails")) : []
            docs = try Kit.write(
                to: dir, s, copy, subject: subject, files: films, shots: shots, drop: dropAt, info: info,
                thumbs: thumbs, songs: songs)
        }
        return Output(
            folder: dir, films: films, docs: docs, clips: made, titles: titles, body: text, warnings: warnings)
    }

    /// Runs work that may fail for one clip without stopping the rest; cancelling still stops everything.
    private static func soft<T: Sendable>(_ f: () async throws -> T) async throws -> T? {
        do { return try await f() } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    static func thumbnails(_ info: [ClipInfo], _ g: Grader, _ dir: URL) async throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var all = info.enumerated().flatMap { i, c in c.frames.map { (i, $0) } }.sorted { a, b in v(a.1) > v(b.1) }
        var out: [URL] = []
        func v(_ f: FrameInfo) -> Float {
            f.score + (f.person != nil ? 0.4 : 0) + f.beauty * 0.6 + f.action * 0.8 - f.motion
        }
        while out.count < 3, let (i, f) = all.first {
            all.removeAll { dist($0.1.print, f.print) < 0.8 }
            guard let im = try? await Analyzer.frame(AVURLAsset(url: info[i].clip.url), f.t, 4000, exact: true) else {
                continue
            }
            let (c, _) = Editor.path([f])
            let o = g.apply(Renderer.reframe(CIImage(cgImage: im), 1280, 720, center: c, zoom: 1), gamma: info[i].gamma)
            guard let cg = Grader.context.createCGImage(o, from: o.extent, format: .RGBA8, colorSpace: Grader.space)
            else { continue }
            let u = dir.appendingPathComponent("thumbnail_\(out.count + 1).jpg")
            Analyzer.writeJPEG(cg, u, quality: 0.88)
            out.append(u)
        }
        return out
    }
}

final class Meter: @unchecked Sendable {
    private var v: [Int: Double] = [:]
    private let l = NSLock()
    func set(_ k: Int, _ x: Double) -> Double {
        l.withLock {
            v[k] = max(v[k] ?? 0, x)
            return v.values.reduce(0, +)
        }
    }
}
