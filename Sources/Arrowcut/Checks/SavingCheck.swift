import AVFoundation
import AppKit

/// Writes a storyboard to text and reads it again, as after quitting.
func reread(_ b: Board) -> Board? {
    let x = Saved(
        clips: b.info.map(\.tag), music: b.score.base, now: Step(film: b.state, at: 0), past: [], note: nil,
        edited: true)
    guard let d = try? JSONEncoder().encode(x), let y = try? JSONDecoder().decode(Saved.self, from: d),
        y.now.film.sound(b.info)
    else { return nil }
    return Board(b.info, b.s, y.now.film, score: y.music.map { Score(b.score.reel!, $0) } ?? .silent)
}
/// Checks that a storyboard that was saved and read again is the same, and goes on the same way whatever is done next.
func keeping(_ first: Board, _ rule: (Bool, String) -> Void) {
    let name = first.s.template.rawValue
    var seed: UInt64 = 23
    var films = 0
    func dice(_ k: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(k))
    }
    func same(_ a: Board, _ b: Board, _ what: String) {
        films += 1
        rule(a.state == b.state, what + ": it is different after saving")
        rule(
            a.score.beats == b.score.beats && a.score.hit == b.score.hit && a.hasDrop == b.hasDrop,
            what + ": the beats are different after saving")
        rule(
            a.shots.map(\.c0) == b.shots.map(\.c0) && a.shots.map(\.blackLead) == b.shots.map(\.blackLead),
            what + ": the framing is different after saving")
    }
    func step(_ b: inout Board, _ k: Int, _ i: Int, _ j: Int) {
        let n = b.slots.count
        let i = i % n
        let j = j % n
        switch k {
        case 0: b.move(i, to: j)
        case 1: b.swap(i)
        case 2: b.insert(b.suggest(i % b.info.count), at: j)
        case 3:
            let t = b.slots[i].take
            b.trim(i, to: b.piece(t.clip, t.a + 0.1, t.a + t.len * 0.8, speed: t.speed))
        case 4: b.remove(i)
        case 5: b.pin(i)
        case 6: b.another()
        case 7: b.land(i)
        case 8: b.skip(b.slots[i].take.clip)
        default: b.unskip()
        }
    }
    var b = first
    var past: [Board.State] = []
    for r in 0..<40 {
        guard let c = reread(b) else { return rule(false, "step \(r): a saved storyboard can't be read") }
        same(b, c, "step \(r)")
        // The same thing done to both must have the same result.
        let k = r < 10 ? r : dice(10)
        let i = dice(50)
        let j = dice(50)
        past.append(b.state)
        var x = b
        var y = c
        step(&x, k, i, j)
        step(&y, k, i, j)
        same(x, y, "step \(r), then action \(k)")
        if first.score.reel != nil, r % 13 == 0 {
            let p = x.score.pcm()
            let q = y.score.pcm()
            rule(p.l == q.l && p.r == q.r, "step \(r): the music sounds different after saving")
        }
        rule(y.options(for: 0) == x.options(for: 0), "step \(r): other shots are offered after saving")
        b = x
    }
    // Going back works from what was written, too.
    for (r, s) in past.enumerated().reversed() {
        b = b.at(s)
        rule(b.state == s, "back to step \(r) isn't that step")
    }
    var x = b
    var y = first
    for k in 0..<8 {
        step(&x, k, 3 * k, 5 * k)
        step(&y, k, 3 * k, 5 * k)
    }
    same(x, y, "all the way back")
    print("# \(name) saving: \(films) storyboards the same after writing and reading")
}

/// `--keep-check <folder>`: saves and reads back what was seen in the footage, then changes copies of the folder in every
/// way a person might and goes on with the same storyboard.
func checkSaving(_ dir: URL, _ at: URL) async throws -> Int {
    let fm = FileManager.default
    let quiet: @Sendable (Update) -> Void = { _ in }
    var fails = 0
    func say(_ ok: Bool, _ what: String) {
        print(ok ? "ok    " : "WRONG ", what)
        if !ok { fails += 1 }
    }
    func since(_ t: Date) -> String { String(format: "%.2f s", Date().timeIntervalSince(t)) }
    try? fm.removeItem(at: at)
    try fm.createDirectory(at: at, withIntermediateDirectories: true)
    let store = Store(at.appendingPathComponent("store"))
    let clips = try await Analyzer.scan(dir).clips
    var s = Settings()
    s.length = 20
    s.look = .teal
    s.name = "Someone"
    var t0 = Date()
    let d = try await Pipeline.prepare(clips, s, tell: quiet)
    print("       \(clips.count) clips watched in", since(t0))
    func file(_ b: Board, _ past: [Board] = []) -> Saved {
        Saved(
            clips: b.info.map(\.tag), music: b.score.base, now: Step(film: b.state, at: 1),
            past: past.map { Step(film: $0.state, at: 0) }, note: nil, edited: true)
    }
    func project(_ dir: URL, _ b: Board, _ past: [Board] = []) -> Project {
        var p = Project(dir)
        p.clips = b.info.map(\.tag)
        let f = Project.Film(
            id: UUID().uuidString, s: b.s, music: nil, shots: b.slots.count, seconds: b.cuts.last!, used: Date(),
            edited: true)
        p.films = [f]
        store.save(p, f, file(b, past), face: b.info[0].clip.thumb)
        store.save(p, Draft(info: b.info))
        return p
    }

    // 1. What was seen.
    let first = d.board!
    let p0 = project(dir, first)
    t0 = Date()
    store.flush()
    print("       written in", since(t0))
    t0 = Date()
    let back = store.footage(p0, for: clips)
    print(
        "       read in", since(t0), "size",
        (try? Data(contentsOf: at.appendingPathComponent("store/\(p0.id)/footage.plist")).count / 1024) ?? 0, "KB")
    guard let back else {
        say(false, "the watched footage can be read")
        return 1
    }
    func text(_ i: [ClipInfo]) -> [String] {
        i.map {
            "\($0.name) \($0.gamma) \($0.riding) \($0.moments) \($0.labels) "
                + $0.frames.map {
                    "\($0.t) \($0.labels.sorted { $0.key < $1.key }) \($0.beauty) \($0.person as Any) \($0.focus) \($0.sharp) \($0.motion) \($0.luma) \($0.shade) \($0.sky) \($0.down) \($0.body as Any) \($0.near) \($0.action) \($0.bad) \($0.score)"
                }.joined()
        }
    }
    say(
        text(back.info) == text(d.info)
            && zip(back.info, d.info).allSatisfy { zip($0.frames, $1.frames).allSatisfy { $0.print == $1.print } },
        "the watched footage is the same to the last digit, \(d.info.map(\.frames.count).reduce(0, +)) looks")
    say(back.fresh(clips).isEmpty, "nothing has to be watched again")
    // With the same music for both: listening to a track twice can place a join one picture earlier or later.
    for t in Template.allCases {
        var q = s
        q.template = t
        let a = try await Pipeline.prepare(clips, q, known: d, tell: quiet).board!
        let b =
            t == .vlog
            ? try await Pipeline.prepare(clips, q, known: back, tell: quiet).board!
            : Board(back.info, q, cuts: a.cuts, drop: a.drop, score: a.score)
        let shots = a.slots == b.slots && a.cuts == b.cuts
        say(
            t == .vlog ? shots : a.state == b.state,
            "\(t.rawValue): the same film from saved footage\(a.state == b.state ? "" : ", shots \(shots), music \(a.score.cut) and \(b.score.cut)")"
        )
    }
    say(store.projects().map(\.id) == [p0.id] && store.picture(p0) != nil, "the folder is listed, with a picture")
    say(store.projects().first?.last?.s == s, "with all its settings")

    // 2. An edited film, in folders that change.
    var film = first
    var past = [first]
    film.move(0, to: 2)
    past.append(film)
    let used = film.slots[1].take.clip
    film.insert(film.suggest((used + 1) % clips.count), at: 1)
    past.append(film)
    film.trim(3, to: film.piece(film.slots[3].take.clip, 0.4, 1.9))
    let names = clips.map(\.url.lastPathComponent)
    let usedNow = Set(film.slots.map(\.take.clip))
    func folder(_ n: String, _ without: Set<Int> = []) throws -> URL {
        let u = at.appendingPathComponent(n)
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        for (i, c) in clips.enumerated() where !without.contains(i) {
            try fm.copyItem(at: c.url, to: u.appendingPathComponent(names[i]))
        }
        return u
    }
    /// Opens a folder as the app does.
    func open(_ u: URL, _ what: String) async throws -> (Draft, Project, Int)? {
        let c = try await Analyzer.scan(u).clips
        guard var p = store.project(for: u, c) else {
            say(false, what + ": the storyboard is found")
            return nil
        }
        p.moved(to: u)
        let f = p.last!
        let k = store.footage(p, for: c)
        let new = k?.fresh(c) ?? c
        do {
            return (
                try await Pipeline.prepare(c, f.s, known: k, saved: try store.load(p, f), tell: quiet), p, new.count
            )
        } catch {
            say(false, what + ": " + error.localizedDescription)
            return nil
        }
    }
    /// The film described by its files, not by their place in the list.
    func told(_ b: Board) -> [String] {
        b.slots.map {
            "\($0.id) \(b.info[$0.take.clip].clip.tag.size) \($0.take.a) \($0.take.len) \($0.take.speed) \($0.pinned) \($0.exact)"
        } + b.cuts.map { "\($0)" } + b.score.parts.map { "\($0)" }
    }
    let a = try folder("a")
    _ = project(a, film, past)
    if let (x, _, new) = try await open(a, "same folder") {
        say(
            told(x.board!) == told(film) && x.at == 1 && x.past.count == 3 && new == 0 && x.news == nil,
            "the same folder: the same film with 3 steps back")
    }
    let moved = at.appendingPathComponent("moved and renamed")
    let was = a.standardizedFileURL.path
    try fm.moveItem(at: a, to: moved)
    if let p = store.projects().first(where: { $0.path == was }) {
        say(
            Store.find(p)?.resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path,
            "a folder that was renamed is found from the start screen")
    } else {
        say(false, "the renamed folder is listed")
    }
    if let (x, p, _) = try await open(moved, "renamed folder") {
        say(told(x.board!) == told(film) && p.path == moved.standardizedFileURL.path, "a renamed folder: the same film")
    }
    let one = usedNow.min()!
    try fm.moveItem(at: moved.appendingPathComponent(names[one]), to: moved.appendingPathComponent("zz new name.mp4"))
    if let (x, _, new) = try await open(moved, "renamed clip") {
        say(
            told(x.board!) == told(film) && new == 0 && x.past.count == 3
                && x.board!.info.map(\.clip.url.lastPathComponent) != names,
            "a renamed clip: the same film, though the clips are in another order")
        var y = x.board!
        y = y.at(x.past[0].film)
        say(told(y) == told(first), "and going back gives the first film")
    }

    // Clips that came or went.
    let spare = (0..<clips.count).first { !usedNow.contains($0) }
    if let spare {
        let b = try folder("b", [spare])
        let info = d.info.filter { $0.clip.id != spare }
        var q = try await Pipeline.prepare(clips.filter { $0.id != spare }, s, known: Draft(info: info), tell: quiet)
            .board!
        q.move(1, to: 0)
        _ = project(b, q)
        try fm.copyItem(at: clips[spare].url, to: b.appendingPathComponent(names[spare]))
        t0 = Date()
        if let (x, _, new) = try await open(b, "new clip") {
            say(
                told(x.board!) == told(q) && new == 1 && x.board!.info.count == clips.count,
                "a new clip: only that one is watched (\(since(t0))), the film stays the same")
            say(x.news?.contains("1 new clip") == true, x.news ?? "nothing said")
            // Vision's readings can differ in the last digits from one time to the next; what is made of them must not.
            let u = x.info.first { $0.clip.url.lastPathComponent == names[spare] }!
            let v = d.info[spare]
            say(
                u.frames.map(\.bad) == v.frames.map(\.bad) && u.moments.map(\.kind) == v.moments.map(\.kind)
                    && zip(u.moments, v.moments).allSatisfy { abs($0.t - $1.t) < 0.3 } && u.riding == v.riding,
                "and it is judged like the others: \(v.moments.count) key moments")
            for (i, j) in zip(u.frames, v.frames)
            where text([ClipInfo(clip: u.clip, frames: [i], gamma: 1, labels: [])])
                != text([ClipInfo(clip: u.clip, frames: [j], gamma: 1, labels: [])])
            {
                print(
                    "       at \(i.t): score \(i.score) \(j.score) beauty \(i.beauty) \(j.beauty) action \(i.action) \(j.action) person \(i.person?.height ?? 0) \(j.person?.height ?? 0)"
                )
                break
            }
            if u.labels.map(\.0) != v.labels.map(\.0) { print("       labels in another order") }
        }
        try fm.removeItem(at: b.appendingPathComponent(names[spare]))
        let c = try folder("c")
        _ = project(c, film, past)
        try fm.removeItem(at: c.appendingPathComponent(names[spare]))
        if let (x, _, _) = try await open(c, "unused clip gone") {
            say(told(x.board!) == told(film), "a clip the film doesn't use is gone: the same film")
            say(x.news?.contains("didn't use") == true, x.news ?? "nothing said")
        }
    }
    let c = try folder("d")
    _ = project(c, film, past)
    try fm.removeItem(at: c.appendingPathComponent(names[one]))
    if let (x, _, _) = try await open(c, "used clip gone") {
        let b = x.board!
        let rest = zip(b.slots, film.slots).filter { $1.take.clip != one }
        say(
            b.slots.allSatisfy { b.info.indices.contains($0.take.clip) } && b.cuts == film.cuts
                && b.score.parts == film.score.parts,
            "a clip the film uses is gone: the film keeps its length and music")
        say(
            rest.allSatisfy {
                b.info[$0.take.clip].clip.tag.size == clips[$1.take.clip].tag.size && $0.take.a == $1.take.a
                    && $0.pinned == $1.pinned
            }, "every other shot stays")
        say(
            b.repeats == nil
                && b.slots.allSatisfy { t in
                    b.info[t.take.clip].window(t.take.a, t.take.a + t.take.len).allSatisfy { !$0.bad } || t.exact
                }, "the new shots are good ones, no moment twice")
        say(x.past.isEmpty && x.news?.contains("replaced") == true, x.news ?? "nothing said")
        for i in b.slots.indices { _ = b.options(for: i) }
        var y = b
        y.another()
        y.move(0, to: 2)
        y.remove(1)
    }
    // Hardly anything left.
    let e = try folder("e")
    _ = project(e, film, past)
    for (i, n) in names.enumerated() where i != one { try fm.removeItem(at: e.appendingPathComponent(n)) }
    if let (x, _, _) = try await open(e, "one clip left") {
        say(x.board!.slots.allSatisfy { $0.take.clip == 0 }, "only one clip is left: the film is made from that")
        var y = x.board!
        y.another()
        y.swap(0)
    }
    // Other footage in the same place is another matter.
    try fm.removeItem(at: e.appendingPathComponent(names[one]))
    try fm.copyItem(at: clips[(one + 1) % clips.count].url, to: e.appendingPathComponent("other.mp4"))
    var other = film
    other.skip((one + 1) % clips.count)
    let lone = try await Analyzer.scan(e).clips
    let hit = store.project(for: at.appendingPathComponent("nowhere"), lone)
    say(hit == nil, "a folder that only shares one clip isn't taken for another")

    // 3. A track of the user's own.
    let song = at.appendingPathComponent("song.mp3")
    try fm.copyItem(at: Track.heroicAge.url!, to: song)
    s.customMusic = song
    var own = try await Pipeline.prepare(clips, s, known: d, tell: quiet).board!
    own.move(1, to: 3)
    let g = try folder("g")
    var p = project(g, own)
    p.films[0].music = try song.bookmarkData()
    store.save(p, p.films[0], file(own), face: nil)
    let elsewhere = at.appendingPathComponent("music/moved song.mp3")
    try fm.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.moveItem(at: song, to: elsewhere)
    if let (x, q, _) = try await open(g, "moved song") {
        say(
            told(x.board!) == told(own) && q.last?.s.customMusic?.lastPathComponent == "moved song.mp3",
            "the user's own track was moved: it is found, the film is the same")
    }
    try fm.removeItem(at: elsewhere)
    func refusal(_ x: Saved, _ q: Settings, _ known: Draft? = nil) async -> String? {
        do {
            _ = try await Pipeline.prepare(clips, q, known: known ?? d, saved: x, tell: quiet)
            return nil
        } catch { return error.localizedDescription }
    }
    var m = await refusal(file(own), s)
    say(m?.contains("isn't where it was") == true, m ?? "no error")
    try fm.copyItem(at: Track.titans.url!, to: song)
    m = await refusal(file(own), s)
    say(m?.contains("isn't the music") == true, m ?? "no error")
    // A short track is played over and over.
    s.customMusic = nil
    var whole = try await PCM.load(Track.heroicAge.url!)
    whole = whole.slice(20, 28)
    let short = at.appendingPathComponent("short.caf")
    try whole.write(short)
    s.customMusic = short
    let loop = try await Pipeline.prepare(clips, s, known: d, tell: quiet).board!
    let lx = try await Pipeline.prepare(clips, s, known: d, saved: file(loop), tell: quiet).board!
    say(
        lx.state == loop.state && lx.score.pcm().l == loop.score.pcm().l,
        "a short track that is repeated: the same film and sound")
    s.customMusic = nil

    // 4. Files that were damaged.
    var good = file(film, past)
    let raw = try JSONEncoder().encode(good)
    var refused = 0
    var taken = 0
    var seed: UInt64 = 5
    func dice(_ k: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(k))
    }
    for _ in 0..<400 {
        var b = raw
        switch dice(3) {
        case 0: b = b.prefix(dice(b.count))
        case 1: for _ in 0...dice(4) { b[dice(b.count)] = UInt8(dice(256)) }
        default:
            let digits = b.indices.filter { (48...57).contains(b[$0]) }
            for _ in 0...dice(6) { b[digits[dice(digits.count)]] = UInt8(48 + dice(10)) }
        }
        guard let x = try? JSONDecoder().decode(Saved.self, from: b) else {
            refused += 1
            continue
        }
        var q = x.now.film.following(Dictionary(uniqueKeysWithValues: d.info.indices.map { ($0, $0) }))
        q.adjust(to: d.info)
        guard q.sound(d.info) else {
            refused += 1
            continue
        }
        let z = Board(d.info, film.s, q, score: x.music.map { Score(film.score.reel!, $0) } ?? .silent)
        _ = z.shots
        _ = z.options(for: 0)
        _ = z.score.pcm()
        var w = z
        w.move(0, to: 1)
        w.another()
        taken += 1
    }
    say(true, "400 damaged storyboards: \(refused) turned away, \(taken) still usable, no crash")
    let plist = at.appendingPathComponent("store/\(p0.id)/footage.plist")
    let whole2 = try Data(contentsOf: plist)
    var none = 0
    for _ in 0..<40 {
        var b = whole2
        if dice(2) == 0 {
            b = b.prefix(dice(b.count))
        } else {
            for _ in 0...dice(30) { b[dice(b.count)] = UInt8(dice(256)) }
        }
        try b.write(to: plist)
        if store.footage(p0, for: clips) == nil { none += 1 }
    }
    say(true, "40 damaged footage files: \(none) turned away, no crash")
    try fm.removeItem(at: plist)
    say(store.footage(p0, for: clips) == nil, "without that file, the clips are watched again")
    let again = try await Pipeline.prepare(clips, film.s, known: nil, saved: good, tell: quiet)
    say(told(again.board!) == told(film), "and the film is still the same")
    good.version = 1
    try Data("{".utf8).write(to: at.appendingPathComponent("store/\(p0.id)/about.json"))
    say(!store.projects().contains { $0.id == p0.id }, "a damaged list entry is left out")

    // 5. A disk that can't be written to.
    let shut = at.appendingPathComponent("shut")
    try fm.createDirectory(at: shut, withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut.path)
    let no = Store(shut)
    var pp = Project(dir)
    pp.films = p0.films
    no.save(pp, pp.films[0], good, face: nil)
    let why = no.flush()
    say(why != nil, "a full or locked disk is noticed: \(why ?? "")")
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut.path)
    no.save(pp, pp.films[0], good, face: nil)
    say(no.flush() == nil && no.projects().count == 1, "and the next change is saved once there is room")
    // Many changes at once: only the last has to be written, and it always is.
    t0 = Date()
    for k in 0..<200 {
        var x = good
        x.now.at = k
        store.save(p, p.films[0], x, face: nil)
    }
    store.flush()
    let last = try store.load(p, p.films[0]).now.at
    say(last == 199, "200 changes in a row, the last one is on disk after \(since(t0))")
    store.forget(p)
    say(
        !fm.fileExists(atPath: at.appendingPathComponent("store/\(p.id)").path) && fm.fileExists(atPath: g.path),
        "forgetting removes the storyboard and not the footage")
    try? fm.removeItem(at: at)
    print(fails == 0 ? "# all fine" : "# FAILED \(fails)")
    return fails
}
