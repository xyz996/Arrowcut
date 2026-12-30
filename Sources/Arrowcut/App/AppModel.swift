import AVFoundation
import SwiftUI

@MainActor final class AppModel: ObservableObject {
    enum Screen { case start, scanning, setup, working, board, done }
    @Published var screen = Screen.start
    @Published var folder: URL?
    @Published var clips: [Clip] = []
    @Published var bad: [String] = []
    @Published var opts = Settings() {
        didSet { if opts.look != oldValue.look || opts.strength != oldValue.strength { regrade() } }
    }
    @Published var picked = 0 { didSet { loadHero() } }
    @Published var hero: CGImage?
    @Published var graded: CGImage?
    @Published var swatches: [Look: CGImage] = [:]
    @Published var error: String?
    @Published var stage = Stage.look
    @Published var part = 0.0
    @Published var detail = ""
    @Published var live: CGImage?
    @Published var began = Date()
    @Published var output: Output?
    @Published var plan: [Stage] = []  // what this run goes through
    @Published private(set) var board: BoardModel?
    // The footage as watched, so it is only watched once.
    private var seen: Draft? { didSet { good = seen.map { Vlog.good($0.info) } } }
    private var stored = false  // and that is on disk
    // What was kept from earlier: the folders worked on, and the storyboards of the one that is open.
    @Published private(set) var recent: [Recent] = []
    @Published private(set) var project: Project?
    @Published private(set) var kept: Kept?  // whether the last change is safe on disk
    @Published var opening = "Opening your footage"
    @Published var about = false
    struct Recent: Identifiable {
        var p: Project, picture: CGImage?, here: Bool
        var id: String { p.id }
    }
    enum Kept: Equatable {
        case yes
        case no(String)
    }
    let store = Store.usual()
    private var lookAt = 0.0  // seconds of footage to watch in this run
    private var job: Task<Void, Never>?, heroJob: Task<Void, Never>?, gradeJob: Task<Void, Never>?

    init() {
        store.done = { [weak self] e in self?.kept = e.map(Kept.no) ?? .yes }
        sign()
        look()
    }

    /// Shots were changed, but they couldn't be written to disk.
    var unsaved: Bool { board?.edited == true && store.flush() != nil }
    var unsafe: String? { if case .no(let e) = kept { "Your changes can't be saved: \(e)" } else { nil } }
    /// The storyboard there already is for these settings.
    var waiting: Project.Film? { opts.makesFilm ? project?.film(for: opts) : nil }
    var ready: Bool { opts.makesFilm || opts.namedCopies || opts.coloredClips || opts.youtube }
    var footage: Double { clips.map(\.duration).reduce(0, +) }
    /// How much of it is worth showing, once it was watched.
    private(set) var good: Double?

    /// Reads which folders were worked on before, for the start screen and the menu.
    func look() {
        Task {
            let s = store
            recent = await Task.detached(priority: .userInitiated) {
                s.projects().prefix(12).map { Recent(p: $0, picture: s.picture($0), here: Store.find($0) != nil) }
            }.value
        }
    }
    /// Goes on with the storyboard that was used last in a folder.
    func resume(_ r: Recent) {
        guard let u = Store.find(r.p) else {
            error = "“\(r.p.name)” can't be found. Connect the disk it is on, or choose the folder where it is now."
            screen = .start
            look()
            return
        }
        open(u, resume: true)
    }
    func forget(_ r: Recent) {
        store.forget(r.p)
        recent.removeAll { $0.id == r.id }
        if project?.id == r.id {
            board?.close()
            board = nil
            project = nil
        }
    }

    func open(_ u: URL, resume: Bool = false) {
        let dir =
            u.hasDirectoryPath || (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            ? u : u.deletingLastPathComponent()
        keep()
        job?.cancel()
        error = nil
        opening = resume ? "Opening your storyboard" : "Opening your footage"
        withAnimation { screen = .scanning }
        job = Task {
            do {
                let (c, broken) = try await Analyzer.scan(dir)
                guard !Task.isCancelled else { return }
                let s = store
                let known = await Task.detached(priority: .userInitiated) { () -> (Project, Draft?)? in
                    s.project(for: dir, c).map { p in (p, s.footage(p, for: c)) }
                }.value
                guard !Task.isCancelled else { return }
                guard !c.isEmpty else {
                    let shut = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == nil
                    error =
                        shut
                        ? "macOS doesn't let Arrowcut read “\(dir.lastPathComponent)”. Press Choose Folder and pick it there."
                        : broken.isEmpty
                            ? "There are no videos in “\(dir.lastPathComponent)”. Choose a folder with MP4, MOV or M4V files."
                            : "The videos in “\(dir.lastPathComponent)” are damaged or in a format this Mac can't open."
                    screen = .start
                    look()
                    return
                }
                if resume, known == nil {
                    error = "“\(dir.lastPathComponent)” doesn't have the clips your storyboard was made from."
                    screen = .start
                    look()
                    return
                }
                clips = c
                bad = broken
                swatches = [:]
                seen = known?.1
                stored = seen?.fresh(c).isEmpty == true
                board?.close()
                board = nil
                kept = nil
                project = known?.0 ?? Project(dir)
                project?.moved(to: dir)
                // What a video is called and about belongs to its folder.
                if dir != folder {
                    opts.title = ""
                    opts.topic = ""
                }
                folder = dir
                if let f = project?.last {
                    opts = f.s
                    if opts.name.isEmpty { sign() }
                }
                picked = c.indices.max { c[$0].thumbScore < c[$1].thumbScore } ?? 0
                if resume, waiting != nil {
                    start(show: true)
                } else {
                    withAnimation(.smooth(duration: 0.5)) { screen = .setup }
                }
            } catch {
                self.error = error.localizedDescription
                screen = .start
                look()
            }
        }
    }
    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Use This Folder"
        p.message = "Choose the folder with your raw videos"
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    func chooseMusic() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.prompt = "Use This Track"
        guard p.runModal() == .OK, let u = p.url else { return }
        Task {
            if (try? await AVURLAsset(url: u).loadTracks(withMediaType: .audio).isEmpty) == false {
                opts.customMusic = u
                error = nil
            } else {
                error = "“\(u.lastPathComponent)” can't be played. Choose an MP3, M4A, WAV or AIFF file."
            }
        }
    }

    /// Fills in the name, line and logo used before.
    private func sign() {
        if let me = store.me {
            opts.name = me.name
            opts.line = me.line
            opts.ending = me.ending
            opts.logo = store.logo(named: me.logo)
        }
    }
    func chooseLogo() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image, .pdf]
        p.prompt = "Use This Logo"
        p.message = "A PNG with a see-through background looks best"
        if p.runModal() == .OK, let u = p.url { use(logo: u) }
    }
    func use(logo u: URL) {
        do {
            opts.logo = try store.logo(u)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func loadHero() {
        guard clips.indices.contains(picked) else { return }
        let c = clips[picked]
        hero = c.thumb
        regrade()
        makeSwatches()
        heroJob?.cancel()
        heroJob = Task {
            guard let im = try? await Analyzer.frame(AVURLAsset(url: c.url), c.thumbTime, 1600), !Task.isCancelled
            else { return }
            hero = im
            regrade()
        }
    }
    private func regrade() {
        guard let h = hero else { return }
        let l = opts.look
        let k = opts.strength
        gradeJob?.cancel()
        gradeJob = Task {
            let r = await Task.detached(priority: .userInitiated) { Grader(l, k).preview(h) }.value
            if !Task.isCancelled { graded = r }
        }
    }
    private func makeSwatches() {
        guard clips.indices.contains(picked), let t = clips[picked].thumb else { return }
        Task {
            for l in Look.allCases {
                if let i = await Task.detached(priority: .utility, operation: { Grader(l, 0.95).preview(t) }).value {
                    swatches[l] = i
                }
            }
        }
    }

    /// Watches the footage and chooses the shots, then shows them or goes straight on to the video.
    /// `over`: puts a new storyboard in the place of the one there is for these settings. `show`: stops at the storyboard in any case.
    func start(over: Bool = false, show: Bool = false) {
        guard let folder, let project, ready else { return }
        if store.me != nil || !opts.name.isEmpty || opts.ending { store.save(opts) }
        // Choices already made still count if they fit these settings.
        if !over, opts.makesFilm, let b = board, b.board.fits(opts), opts.review || b.edited {
            error = nil
            b.restyle(opts)
            keep()
            if opts.review { withAnimation(.smooth(duration: 0.4)) { screen = .board } } else { make() }
            return
        }
        keep()
        let s = opts
        let c = clips
        let known = seen
        let check = s.makesFilm && (s.review || show)
        let film = over ? nil : waiting
        let store = store
        let new = known?.fresh(c) ?? c
        // With everything known there is nothing to wait for that would be worth a screen of its own.
        let quick = check && film != nil && new.isEmpty
        if quick { opening = "Opening your storyboard" }
        lookAt = new.map(\.duration).reduce(0, +)
        run(
            Pipeline.stages(s, watched: new.isEmpty, chosen: film != nil).filter {
                !check || $0.rawValue <= Stage.cut.rawValue
            }, back: .setup, on: quick ? .scanning : .working
        ) { [weak self] tell in
            let d = try await Task.detached(priority: .userInitiated) {
                try await Pipeline.prepare(
                    c, s, known: known, saved: film.map { try store.load(project, $0) }, tell: tell)
            }.cancellable()
            guard let self else { return }
            seen = Draft(info: d.info, failed: d.failed)
            board?.close()
            board = BoardModel(d, s)
            // Without a film there is nothing to go on with, so nothing is kept.
            if let seen, board != nil, !stored || !new.isEmpty || d.heard {
                store.save(project, seen)
                stored = true
            }
            board?.changed = { [weak self] in self?.keep() }
            keep()
            if check, let b = board {
                await b.show()
                try Task.checkCancellation()
                keep()
                withAnimation(.smooth(duration: 0.6)) { self.screen = .board }
            } else {
                try await finish(d, folder, s, tell)
            }
        }
    }

    /// Writes the storyboard to disk as it is now.
    func keep() {
        guard var p = project, let b = board else { return }
        // Changes to the look and so on count from when they are made, unless they are for another storyboard.
        let s = b.board.fits(opts) ? opts : b.s
        var f =
            p.film(for: s)
            ?? Project.Film(id: UUID().uuidString, s: s, music: nil, shots: 0, seconds: 0, used: Date(), edited: false)
        if f.s.customMusic != s.customMusic || f.music == nil {
            f.music = s.customMusic.flatMap { try? $0.bookmarkData() }
        }
        f.s = s
        f.shots = b.board.slots.count
        f.seconds = b.board.cuts.last ?? 0
        f.used = Date()
        f.edited = b.edited
        p.films.removeAll { $0.id == f.id }
        p.films.append(f)
        p.clips = b.board.info.map(\.tag)
        project = p
        store.save(p, f, b.saved, face: b.poster)
        if recent.first?.id != p.id { look() }
    }
    /// Makes the video from the storyboard as it is now.
    func make() {
        guard let folder, let b = board else { return }
        let s = opts
        let d = b.draft
        run(
            Pipeline.stages(s, watched: true).filter { $0.rawValue >= Stage.render.rawValue },
            back: s.review ? .board : .setup
        ) { [weak self] tell in try await self?.finish(d, folder, s, tell) }
    }
    /// Back to the shots of the video that was just made.
    func reopen() {
        guard let b = board else { return }
        error = nil
        b.restyle(opts)
        keep()
        withAnimation(.smooth(duration: 0.4)) { screen = .board }
    }

    private func finish(_ d: Draft, _ folder: URL, _ s: Settings, _ tell: @escaping @Sendable (Update) -> Void)
        async throws
    {
        let o = try await Task.detached(priority: .userInitiated) {
            try await Pipeline.make(d, in: folder, s, tell: tell)
        }.cancellable()
        output = o
        withAnimation(.smooth(duration: 0.6)) { screen = .done }
    }
    /// Shows progress while something runs; if it fails or is cancelled, goes back to where it came from.
    private func run(
        _ stages: [Stage], back: Screen, on wait: Screen = .working,
        _ f: @escaping @MainActor (@escaping @Sendable (Update) -> Void) async throws -> Void
    ) {
        error = nil
        plan = stages
        stage = stages.first ?? .look
        part = 0
        detail = ""
        live = nil
        output = nil
        began = Date()
        withAnimation(.smooth(duration: 0.5)) { screen = wait }
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Making a video")
        job = Task {
            defer { ProcessInfo.processInfo.endActivity(awake) }
            do {
                try await f { [weak self] u in Task { @MainActor [weak self] in self?.take(u) } }
                if wait == .working {
                    NSSound(named: "Glass")?.play()
                    NSApp.requestUserAttention(.informationalRequest)
                }
            } catch {
                if !(error is CancellationError) && !Task.isCancelled { self.error = error.localizedDescription }
                withAnimation { screen = back }
            }
        }
    }
    private func take(_ u: Update) {
        guard screen == .working, plan.contains(u.stage), u.stage.rawValue >= stage.rawValue else { return }
        if u.stage != stage {
            stage = u.stage
            part = 0
        }
        part = max(part, min(1, u.part))
        detail = u.detail
        if let i = u.image { live = i }
    }
    /// Saves the storyboard and clears its temporary files before quitting.
    func close() {
        keep()
        store.flush()
        board?.close()
        board = nil
    }
    func cancel() { job?.cancel() }
    /// Stops and waits until the half-made files are gone.
    func stop() async {
        job?.cancel()
        await job?.value
    }

    private func weight(_ s: Stage) -> Double {
        switch s {
        case .look: max(4, lookAt / 32)
        case .music: 1
        case .cut: 0.6
        case .render: Renderer.time(board?.board.cuts.last ?? min(opts.length, footage), opts)
        case .clips: opts.coloredClips ? footage * 0.22 : 0.4
        case .publish: 7
        }
    }
    var overall: Double {
        let st = plan
        let all = st.map(weight).reduce(0, +)
        return (st.filter { $0.rawValue < stage.rawValue }.map(weight).reduce(0, +) + weight(stage) * part)
            / max(all, 0.01)
    }
}

extension Task where Failure == Error {
    /// Waits for a detached task and passes cancellation on to it.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler {
            try await value
        } onCancel: {
            cancel()
        }
    }
}
