import AVFoundation
import Combine
import SwiftUI

/// The storyboard on screen: the film being decided on, what is selected, and how to go back a step.
@MainActor final class BoardModel: ObservableObject {
    enum Side { case shot, clips }
    @Published private(set) var board: Board {
        didSet {
            if !telling {
                telling = true
                Task {
                    telling = false
                    changed?()
                }
            }
        }
    }
    var changed: (() -> Void)?  // told once after every change, to save it
    private var telling = false
    @Published private(set) var selected = 0
    @Published private(set) var options: [Take] = []
    @Published private(set) var faces: [Take: CGImage] = [:]
    @Published private(set) var covers: [Int: CGImage] = [:]  // one picture for each clip
    @Published private(set) var busy = false
    @Published private(set) var trouble: String?
    @Published private(set) var news: String?  // what the last change did to the film
    @Published private(set) var note: String?  // what has become of the footage since last time
    @Published private(set) var cut: Piece  // what the cutting bar shows
    @Published private(set) var watching = false  // the clip itself is on screen instead of the film
    @Published private(set) var open = false  // and it is ready to be seen
    @Published var typing = false  // a time is being typed, so letters aren't commands
    @Published var side = Side.shot { didSet { if side == .shot, cut.slot == nil { select(selected, play: false) } } }
    @Published var tall: Bool {
        didSet {
            if tall != oldValue {
                let on = watching
                let t = viewer.time
                refresh(play: false, stay: on)
                if on { watch { $0.scrub(t) } }
            }
        }
    }
    private(set) var s: Settings
    private(set) var style = 0  // changes with the look
    private var stock: [Take: CGImage] = [:]  // the same pictures before coloring
    var room = 150  // how many to keep
    private var base: Draft, past: [(Board, Int)] = [], marks: [Int: Piece] = [:]
    private var before: [Step]  // steps from before the app was opened
    private let touched: Bool  // it was changed, and not every step back is known any more
    private var loading: Task<Void, Never>?, looking: Task<Void, Never>?, opening: Task<Void, Never>?,
        pending: Task<Void, Never>?, bag: Set<AnyCancellable> = []
    private var loaded = false, eager = false, returning = false  // on the way back from a clip to the film
    private var held: (clip: Int, tall: Bool, style: Int)?, then: ((Preview) -> Void)?
    let preview: Preview, viewer: Preview, tiles = Tiles(), carry = Carry()

    /// Nothing is played or drawn until `show`.
    init?(_ d: Draft, _ s: Settings) {
        guard let b = d.board, b.slots.indices.contains(d.at) else { return nil }
        board = b
        base = d
        self.s = s
        tall = !s.landscape
        preview = Preview()
        viewer = Preview()
        cut = Piece(b.slots[d.at].take, slot: b.slots[d.at].id)
        selected = d.at
        note = d.news ?? (d.edited ? nil : d.note)
        before = d.past
        touched = d.edited && (d.past.isEmpty || d.past.count >= Saved.steps(b.slots.count))
        preview.$time.sink { [weak self] t in self?.follow(t) }.store(in: &bag)
        preview.$playing.removeDuplicates().sink { [weak self] on in
            if !on, let me = self, me.preview.whole { Task { @MainActor in me.look() } }
        }.store(in: &bag)
    }
    /// What the film would be made from right now.
    var draft: Draft {
        var d = base
        d.board = board
        if abs((base.board?.cuts.last ?? 0) - (board.cuts.last ?? 0)) > 1 { d.note = nil }
        return d
    }
    /// There is a step to go back to.
    var undoable: Bool { !past.isEmpty || !before.isEmpty }
    /// The shots aren't just the ones the app chose.
    var edited: Bool { undoable || touched }
    /// The storyboard as it is written to disk, with the last steps back.
    var saved: Saved {
        let most = Saved.steps(board.slots.count)
        let steps =
            before.suffix(max(0, most - past.count)) + past.suffix(most).map { Step(film: $0.0.state, at: $0.1) }
        return Saved(
            clips: board.info.map(\.tag), music: board.score.base, now: Step(film: board.state, at: selected),
            past: Array(steps), note: base.note, edited: edited)
    }
    /// The picture that stands for the film: its big moment.
    var poster: CGImage? {
        let x = board.slots[board.drop ?? board.slots.count - 1]
        return faces[x.take] ?? faces[x.home]
    }
    var pinned: Int { board.slots.filter(\.pinned).count }
    var slot: Board.Slot { board.slots[selected] }
    /// The film is running, so the selection moves along with it.
    var rolling: Bool { preview.playing && preview.whole }

    /// Draws the cards first, so the screen never opens empty.
    /// Those of a long film that aren't on screen yet follow while it is being looked at.
    func show() async {
        await cover()
        await draw(near(selected, 32))
        refresh(play: false)
    }
    /// The shots around one, nearest first.
    private func near(_ i: Int, _ most: Int = .max) -> [Take] {
        Array(board.slots.indices.sorted { abs($0 - i) < abs($1 - i) }.prefix(most)).map { board.slots[$0].take }
    }
    func close() {
        for t in [loading, looking, opening, pending, seeking] { t?.cancel() }
        preview.close()
        viewer.close()
    }
    func restyle(_ n: Settings) {
        let redraw = n.look != s.look || n.strength != s.strength
        s = n
        if redraw {
            style += 1
            tiles.clear()
            let t = near(selected) + options
            Task {
                faces = [:]
                await cover()
                await draw(t)
            }
        }
        if tall ? !n.vertical : !n.landscape { tall = !n.landscape }
        refresh(play: false)
    }

    func select(_ i: Int, play: Bool = true) {
        guard board.slots.indices.contains(i) else { return }
        if i != selected {
            selected = i
            options = []
            news = nil
        }
        leave()
        sync()
        if loaded { preview.show(board.shot(i), play: play) }
        look()
    }
    func step(_ d: Int) { select(clamp(selected + d, 0, board.slots.count - 1)) }
    private func follow(_ t: Double) {
        guard rolling, let i = board.cuts.dropLast().lastIndex(where: { $0 <= t + 0.01 }), i != selected,
            board.slots.indices.contains(i)
        else { return }
        selected = i
        options = []
        sync()
    }
    /// Shows the selected shot on the cutting bar.
    private func sync() {
        let p = Piece(slot.take, slot: slot.id)
        if p != cut { cut = p }
    }

    // MARK: Clips

    /// Opens a clip from the library: it plays the piece that would be added.
    func browse(_ c: Int, play: Bool = true) {
        if side != .clips { side = .clips }
        if cut.slot != nil || cut.clip != c { cut = marks[c] ?? Piece(board.suggest(c)) }
        news = nil
        watch { [weak self] v in if let me = self { v.show(me.framing, play: play) } }
    }
    /// Puts the piece on the cutting bar into the film, after the selected shot.
    func add() {
        if cut.slot == nil {
            insert(board.piece(cut.clip, cut.a, cut.b, speed: cut.speed, hit: cut.hit), at: selected + 1)
        }
    }
    private func insert(_ t: Take, at k: Int) {
        edit { b in
            b.insert(t, at: k)
            return k
        } say: { was, b, i in
            "Added as shot \(i + 1). The film is now \(timecode(b.cuts.last!))." + Self.tune(was, b)
        } done: { [weak self] in
            self?.marks[t.clip] = nil
            self?.carry.clear()
        }
    }
    /// Picks a clip up from the library, puts it down again.
    func lift(_ c: Int, _ p: CGPoint) {
        preview.pause()
        viewer.pause()
        let m = cut.slot == nil && cut.clip == c ? cut : marks[c] ?? Piece(board.suggest(c))
        let t = board.piece(c, m.a, m.b, speed: m.speed, hit: m.hit)
        carry.lift(t, p)
        Task { await draw([t]) }
    }
    func letGo() {
        guard let (t, k) = carry.drop() else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(170))
            while busy { try? await Task.sleep(for: .milliseconds(10)) }
            insert(t, at: k)
        }
    }

    /// The piece on the cutting bar, framed as the film would show it, in the clip's own time.
    private var framing: Shot {
        var x = board.shot(board.piece(cut.clip, cut.a, cut.b, speed: cut.speed), from: cut.a, to: cut.b)
        x.speed = 1
        return x
    }
    /// The moment of the clip that is on screen.
    var now: Double {
        if watching { return viewer.time }
        guard board.cuts.indices.contains(selected + 1) else { return 0 }
        let t = slot.take
        return clamp(t.source(at: max(0, preview.time - board.cuts[selected])), t.a, t.a + t.len)
    }
    /// Puts the clip itself on screen, then does something with it.
    private func watch(_ f: @escaping (Preview) -> Void) {
        preview.pause()
        watching = true
        returning = false
        viewer.pace = cut.speed
        viewer.hit = cut.hit
        let want = (cut.clip, tall, style)
        if let held, held == want {
            if open {
                viewer.reframe(framing)
                f(viewer)
            } else {
                then = f
            }
            return
        }
        held = want
        then = f
        open = false
        viewer.pause()
        opening?.cancel()
        let x = framing
        let info = board.info
        opening = Task {
            do {
                try await viewer.open(x, info, s, tall: want.1)
                guard !Task.isCancelled else { return }
                open = true
                viewer.reframe(framing)
                then?(viewer)
                then = nil
            } catch {
                if !Task.isCancelled {
                    held = nil
                    watching = false
                    trouble = "This clip can't play: \(error.localizedDescription)"
                }
            }
        }
    }
    /// Back from a clip to the film.
    private func leave() {
        returning = false
        if watching {
            viewer.pause()
            then = nil
            watching = false
        }
    }
    func back() { if watching || cut.slot == nil { select(selected, play: false) } }
    /// Shows a moment of the clip without changing anything.
    func look(at t: Double) {
        let t = clamp(t, 0, board.info[cut.clip].clip.duration - 0.05)
        if watching, open { viewer.scrub(t) } else { watch { $0.scrub(t) } }
    }

    // MARK: Cutting

    /// Changes the piece while a handle is held; `see` is the moment to look at.
    func put(_ p: Piece, see: Double? = nil) {
        if p != cut {
            cut = p
            if p.slot == nil { marks[p.clip] = p }
        }
        if let see { look(at: see) }
    }
    private var least: Double { min(Board.shortest * cut.speed, long) }
    private var long: Double { board.info[cut.clip].clip.duration }
    func drag(_ p0: Piece, from d: Double) {
        var p = p0
        p.a = clamp(p0.a + d, 0, max(0, p0.b - least))
        put(p, see: p.a)
    }
    func drag(_ p0: Piece, to d: Double) {
        var p = p0
        p.b = clamp(p0.b + d, min(long, p0.a + least), long)
        put(p, see: p.b - 1 / Renderer.fps)
    }
    func drag(_ p0: Piece, both d: Double) {
        var p = p0
        let d = clamp(d, -p0.a, max(0, long - p0.b))
        p.a += d
        p.b += d
        put(p, see: p.a)
    }
    /// The change is done. A shot of the film is cut now and played; `stay` keeps watching the clip.
    func finish(stay: Bool = false) {
        guard let id = cut.slot else {
            watch { _ in }
            return
        }
        let p = cut
        pending?.cancel()
        pending = Task {
            while busy { try? await Task.sleep(for: .milliseconds(10)) }
            guard !Task.isCancelled, let i = board.slots.firstIndex(where: { $0.id == id }) else { return }
            let t = board.piece(p.clip, p.a, p.b, speed: p.speed, hit: p.hit)
            let was = board.slots[i].take
            let word = hint
            hint = nil
            guard abs(t.a - was.a) > 0.001 || abs(t.len - was.len) > 0.001 || t.speed != was.speed || t.hit != was.hit
            else {
                if !stay { select(i, play: false) }
                return
            }
            edit(play: !stay, stay: stay) { b in
                b.trim(i, to: t)
                return i
            } say: { was, b, i in
                (word.map { $0 + " " } ?? "")
                    + "Shot \(i + 1) is now \(String(format: "%.1f", t.len / t.speed)) seconds"
                    + (timecode(was.cuts.last!) == timecode(b.cuts.last!)
                        ? "." : " and the film \(timecode(b.cuts.last!)).") + Self.tune(was, b)
            }
        }
    }
    func set(from t: Double) {
        drag(cut, from: t - cut.a)
        finish()
    }
    func set(to t: Double) {
        drag(cut, to: t - cut.b)
        finish()
    }
    /// Slow motion shows the same piece for longer. A time-lapse shows more of the clip, so that the shot stays about as
    /// long as it was. Trying one speed after another always starts from the piece as it was cut.
    func set(speed v: Double) { change(v, nil) }
    /// Runs as filmed, but slows down for one moment.
    func slow(at t: Double) {
        var p = cut
        if p.speed > 1 { p = tried?.was ?? p }
        guard p.b - p.a > 0.3 else {
            news = "This shot is too short to slow down in."
            return
        }
        change(1, clamp(t, p.a + 0.1, p.b - 0.1))
    }
    /// Slows down as the arrow leaves the bow.
    func release() {
        let p = cut
        guard !busy else { return }
        seeking?.cancel()
        seeking = Task {
            var q = p
            if q.speed > 1 { q = tried?.was ?? q }
            let t = await Release.search(board.info[q.clip], q.a, q.b)
            guard !Task.isCancelled, cut == p else { return }
            if t == nil { hint = "No arrow was let go here, so it slows down where the most is happening." }
            slow(at: t ?? board.instant(board.piece(q.clip, q.a, q.b)))
            if t == nil, cut.slot == nil {
                news = hint
                hint = nil
            }
        }
    }
    private var seeking: Task<Void, Never>?, hint: String?  // said along with what the next cut did
    private func change(_ v: Double, _ x: Double?) {
        guard v != cut.speed || x != cut.hit, board.speeds(cut.clip).contains(v) else { return }
        func same(_ p: Piece) -> Bool {
            let slack = 0.002 + p.speed / Renderer.fps
            return p.clip == cut.clip && p.slot == cut.slot && p.speed == cut.speed && p.hit == cut.hit
                && abs(p.a - cut.a) < slack && abs(p.b - cut.b) < slack
        }
        let was = tried.flatMap { same($0.now) ? $0.was : nil } ?? cut
        let more = max(1, v) / max(1, was.speed)
        var p = was
        p.speed = v
        p.hit = x
        if let x, was.speed > 1 {
            (p.a, p.b) = board.grow(p.clip, x - 0.15, x + 0.15, to: max(1, cut.length), least: 1)
        }
        if x == nil, more != 1 {
            (p.a, p.b) = board.grow(p.clip, was.a, was.b, to: max((was.b - was.a) * more, Board.shortest * v), least: v)
        } else if p.b - p.a < Board.shortest * v {
            p.b = min(long, p.a + Board.shortest * v)
        }
        put(p)
        tried = (was, p)
        if p.slot == nil {
            watch { [weak self] v in if let me = self { v.show(me.framing, play: true) } }
        } else {
            finish()
        }
    }
    private var tried: (was: Piece, now: Piece)?
    /// Steps through tenths of a second; the film is cut once the stepping stops.
    func nudge(from d: Double = 0, to e: Double = 0) {
        if d != 0 { drag(cut, from: d) } else { drag(cut, to: e) }
        let p = cut
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled, cut == p { finish() }
        }
    }
    /// Starts or ends the piece at the moment on screen, while it keeps playing.
    func mark(start: Bool) {
        let t = now
        let on = watching
        var p = cut
        let was = p.b - p.a
        if start {
            p.a = clamp(t, 0, long - least)
            if p.b < p.a + least { p.b = min(long, p.a + max(was, least)) }
        } else {
            p.b = clamp(t, least, long)
            if p.a > p.b - least { p.a = max(0, p.b - max(was, least)) }
        }
        put(p)
        if p.slot == nil { if on, open { viewer.reframe(framing) } } else { finish(stay: on) }
    }

    // MARK: Decisions

    func pin() {
        past.append((board, selected))
        board.pin(selected)
    }
    func swap() {
        let i = selected
        edit {
            $0.swap(i)
            return i
        }
    }
    func use(_ t: Take) {
        let i = selected
        edit {
            $0.use(t, in: i)
            return i
        }
    }
    func remove() {
        let i = selected
        edit {
            $0.remove(i)
        } say: { was, b, _ in
            timecode(was.cuts.last!) == timecode(b.cuts.last!)
                ? nil : "The film is now \(timecode(b.cuts.last!))." + Self.tune(was, b)
        }
    }
    func skip() {
        let i = selected
        let c = slot.take.clip
        edit {
            $0.skip(c)
            return i
        }
    }
    func unskip() {
        let i = selected
        edit(play: false) {
            $0.unskip()
            return i
        }
    }
    /// Puts a shot somewhere else and fits the music to the new order.
    func move(_ i: Int, to j: Int) {
        guard !busy, board.slots.indices.contains(i), board.slots.indices.contains(j), i != j else { return }
        selected = i
        edit {
            $0.move(i, to: j)
            return j
        } say: { was, b, _ in
            Self.news(was, b)
        }
    }
    func shift(_ d: Int) { move(selected, to: selected + d) }
    /// Puts the big moment of the music on the selected shot.
    func land() {
        let i = selected
        edit(same: "The music can't be cut to put its drop there.") {
            $0.land(i)
            return i
        } say: { was, b, _ in
            Self.news(was, b)
        }
    }
    func another() {
        edit(play: false, same: "Everything that is good is in this film already, so there is no other version.") {
            $0.another()
            return 0
        }
    }
    func undo() {
        guard !busy, undoable else { return }
        let b: Board
        let i: Int
        if let p = past.popLast() {
            (b, i) = p
        } else {
            let p = before.removeLast()
            b = board.at(p.film)
            i = p.at
        }
        pending?.cancel()
        preview.pause()
        withAnimation(.smooth(duration: 0.25)) {
            board = b
            selected = i
            options = []
        }
        news = nil
        note = nil
        leave()
        sync()
        refresh(play: false)
    }
    private static func news(_ was: Board, _ b: Board) -> String? {
        guard b.score.reel != nil else { return nil }
        guard let d = b.drop, b.hasDrop else { return "The cuts are back on the beat." }
        let held = was.drop.map { was.slots[$0].id } == b.slots[d].id
        if b.score.parts == was.score.parts {
            return held
                ? "The cuts are back on the beat." : "The music can't reach that far, so its drop is on shot \(d + 1)."
        }
        return "The music was cut again. Its drop lands on shot \(d + 1), at \(timecode(b.cuts[d]))."
    }
    /// What the music did when the film got longer or shorter.
    private static func tune(_ was: Board, _ b: Board) -> String {
        guard b.score.reel != nil, b.score.parts != was.score.parts else { return "" }
        if let d = b.drop, b.hasDrop, was.drop.map({ was.slots[$0].id }) != b.slots[d].id {
            return " The music can't reach that far, so its drop is on shot \(d + 1)."
        }
        return " The music was cut to match."
    }
    /// Plays the film from here or stops. Pressed while changed shots are still loading, it starts as soon as they are in.
    /// While a clip is on screen, plays that instead.
    func toggle() {
        if watching, !returning {
            if open { viewer.toggle() }
        } else if loaded {
            preview.toggle()
        } else {
            eager.toggle()
        }
    }
    /// `stay` keeps the clip on screen; `same` is said when nothing could be changed.
    private func edit(
        play: Bool = true, stay: Bool = false, same: String? = nil, _ f: @escaping @Sendable (inout Board) -> Int,
        say: ((Board, Board, Int) -> String?)? = nil, done: (() -> Void)? = nil
    ) {
        guard !busy else {
            done?()
            return
        }
        busy = true
        let was = board
        let i = selected
        preview.pause()
        Task {
            let (b, to) = await Task.detached(priority: .userInitiated) {
                var b = was
                let to = f(&b)
                return (b, to)
            }.value
            busy = false
            guard b.slots != was.slots || b.skipped != was.skipped || b.drop != was.drop else {
                done?()
                if let same { news = same }
                return
            }
            past.append((was, i))
            note = nil
            withAnimation(.smooth(duration: 0.25)) {
                board = b
                selected = to
                options = []
                done?()
            }
            news = say?(was, b, to)
            sync()
            refresh(play: play, stay: stay)
        }
    }

    // MARK: Pictures

    private func refresh(play: Bool, stay: Bool = false) {
        let shots = board.shots
        let info = board.info
        let score = board.score
        loading?.cancel()
        loaded = false
        eager = false
        returning = watching && !stay
        if returning { viewer.pause() }
        loading = Task {
            do {
                try await preview.load(shots, info, s, score, tall: tall)
                // The selection may have moved on in the meantime.
                if !Task.isCancelled {
                    trouble = nil
                    loaded = true
                    if !stay { leave() }
                    preview.show(shots[selected], play: play && !eager && !stay)
                    if eager {
                        eager = false
                        preview.toggle()
                    }
                }
            } catch { if !Task.isCancelled { trouble = "The preview can't play: \(error.localizedDescription)" } }
        }
        look()
    }
    /// The best picture there is of a shot. One that was only trimmed keeps its old picture until the new one is drawn.
    func face(_ s: Board.Slot) -> CGImage? { faces[s.take] ?? faces[s.home] ?? covers[s.take.clip] }
    /// Finds and draws what else could go in the selected place.
    private func look() {
        let b = board
        let i = selected
        looking?.cancel()
        looking = Task {
            let o = await Task.detached(priority: .userInitiated) { b.options(for: i) }.value
            guard !Task.isCancelled else { return }
            options = o
            await draw([b.slots[i].take] + o + near(i))
        }
    }
    /// One picture of each clip for the library.
    private func cover() async {
        let g = Grader(s.look, s.strength)
        let info = board.info
        covers = await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (i, c) in info.enumerated() {
                group.addTask {
                    (
                        i,
                        c.clip.thumb.flatMap { t in
                            Self.picture(
                                g.apply(
                                    Renderer.reframe(
                                        CIImage(cgImage: t), 480, 270, center: CGPoint(x: 0.5, y: 0.5), zoom: 1),
                                    gamma: c.gamma))
                        }
                    )
                }
            }
            var out: [Int: CGImage] = [:]
            for await (i, im) in group { out[i] = im }
            return out
        }
    }
    private func draw(_ takes: [Take]) async {
        let b = board
        let g = Grader(s.look, s.strength)
        var todo = takes.filter { faces[$0] == nil }.makeIterator()
        // Old pictures go, but never one that is on screen.
        if stock.count > room {
            let keep = Set(takes + options + board.slots.flatMap { [$0.take, $0.home] })
            stock = stock.filter { keep.contains($0.key) }
            faces = faces.filter { keep.contains($0.key) }
        }
        let have = stock
        await withTaskGroup(of: (Take, CGImage?, CGImage?).self) { group in
            func go() {
                guard !Task.isCancelled, let t = todo.next() else { return }
                let old = have[t]
                let wide = b.slots.count > 60 ? 480 : 800
                group.addTask {
                    let f: CGImage?
                    if let old { f = old } else { f = await Self.frame(b, t, wide) }
                    return (t, f, f.flatMap { Self.color($0, b.info[t.clip].gamma, g) })
                }
            }
            for _ in 0..<6 { go() }
            while let (t, f, im) = await group.next() {
                if let f { stock[t] = f }
                if !Task.isCancelled, let im { faces[t] = im }
                go()
            }
        }
    }
    /// The telling instant of a take, framed like the film.
    nonisolated private static func frame(_ b: Board, _ t: Take, _ wide: Int) async -> CGImage? {
        let at = b.instant(t)
        let x = b.shot(t, from: 0, to: t.len / t.speed)
        let p = t.film(at: at) / t.lasts
        let a = AVURLAsset(url: b.info[t.clip].clip.url)
        var im = try? await Analyzer.frame(a, at, 960, exact: true)
        if im == nil { im = try? await Analyzer.frame(a, at, 960) }
        guard let im else { return nil }
        let ctr = CGPoint(x: x.c0.x + (x.c1.x - x.c0.x) * p, y: x.c0.y + (x.c1.y - x.c0.y) * p)
        return picture(Renderer.reframe(CIImage(cgImage: im), wide, wide * 9 / 16, center: ctr, zoom: 1))
    }
    nonisolated private static func color(_ f: CGImage, _ gamma: Double, _ g: Grader) -> CGImage? {
        picture(g.apply(CIImage(cgImage: f), gamma: gamma))
    }
    nonisolated private static func picture(_ i: CIImage) -> CGImage? {
        Grader.context.createCGImage(i, from: i.extent, format: .RGBA8, colorSpace: Grader.space)
    }
}
