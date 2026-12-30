import AVFoundation

let args = CommandLine.arguments

/// What Arrowcut can do from Terminal, without its window: make a video, and check itself after a change to the code.
/// `Arrowcut.app/Contents/MacOS/Arrowcut --help` lists it. docs/DEVELOPMENT.md says more about the checks.
struct Command {
    let name: String, needs: Int, usage: String, what: String
    let act: (Int) -> Never

    static let all = [
        Command(
            name: "--run", needs: 1, usage: "<folder> [style] [look] [seconds]", what: "makes a video", act: run),
        Command(
            name: "--demo", needs: 1, usage: "<folder> [seconds]", what: "paints a few short clips to try the app with",
            act: demo
        ),
        Command(
            name: "--pick", needs: 1, usage: "<folder> [seconds] [--decide]",
            what: "prints the shots it would use; --decide also checks the storyboard's rules", act: pick),
        Command(
            name: "--frames", needs: 1, usage: "<clip>", what: "prints what it sees in a clip, four times a second",
            act: frames),
        Command(
            name: "--preview", needs: 1, usage: "<folder> [seconds]",
            what: "checks that the preview looks and sounds like the finished video", act: preview),
        Command(
            name: "--speeds", needs: 1, usage: "<folder> --out <folder>", what: "checks slow motion and time-lapse",
            act: speeds),
        Command(
            name: "--releases", needs: 1, usage: "<folder> --out <folder>",
            what: "draws the pictures around every arrow release it finds", act: releases),
        Command(
            name: "--bends", needs: 1, usage: "<folder>", what: "checks slow-mo on release", act: bends),
        Command(
            name: "--titles", needs: 3, usage: "<clip> <logo> <picture>",
            what: "draws every kind of title and end card",
            act: titles),
        Command(
            name: "--keep-check", needs: 2, usage: "<folder> <work folder>",
            what: "checks that storyboards survive moved, changed and damaged files", act: keepCheck),
        Command(
            name: "--music-check", needs: 0, usage: "[-v]", what: "cuts the music in every possible way",
            act: musicCheck),
        Command(
            name: "--steady", needs: 0, usage: "", what: "checks that the same settings always give the same film",
            act: steady),
    ]

    /// Runs what was asked for and quits. Comes back if nothing was, so that the window opens.
    static func run(_ args: [String]) {
        if args.contains("--help") {
            print("Arrowcut opens its window when started without a command.\n")
            for c in all { print("  \(c.name) \(c.usage)\n      \(c.what)") }
            exit(0)
        }
        for c in all {
            if let i = args.firstIndex(of: c.name), args.count > i + c.needs {
                c.act(i)
            }
        }
    }
}

extension Command {
    static func demo(_ i: Int) -> Never {
        Task {
            do {
                for u in try await Demo.make(
                    in: URL(fileURLWithPath: args[i + 1]), seconds: args.count > i + 2 ? Double(args[i + 2]) ?? 9 : 9)
                { print(u.path) }
                exit(0)
            } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    static func frames(_ i: Int) -> Never {
        let u = URL(fileURLWithPath: args[i + 1])
        Task {
            guard let c = try await Analyzer.load(u, 0) else { exit(1) }
            let r = try await Analyzer.analyze(c) { _, _ in }
            for m in r.moments {
                print(
                    String(
                        format: "moment %@ %.2f (%.2f to %.2f) power %.2f", m.kind.rawValue, m.t, m.from, m.to, m.power)
                )
            }
            for f in r.frames {
                print(
                    String(
                        format:
                            "%6.2f score %5.2f beauty %5.2f sky %.2f bad %d near %d aim %.2f person %.2f horse %.2f motion %.3f",
                        f.t, f.score, f.beauty, f.sky, f.bad ? 1 : 0, f.near ? 1 : 0, f.action, f.person?.height ?? 0,
                        f.labels["horse"] ?? 0, f.motion))
            }
            exit(0)
        }
        dispatchMain()
    }
    /// `--pick <folder> [seconds]` prints the shots every template would use, without making a video.
    /// With `--decide` it also swaps, pins, removes and so on, and checks that the storyboard keeps its rules.
    static func pick(_ i: Int) -> Never {
        let dir = URL(fileURLWithPath: args[i + 1])
        let lengths = args.count > i + 2 ? args[i + 2].split(separator: ",").compactMap { Double($0) } : [45]
        Task {
            let t0 = Date()
            func lap(_ n: String) { print("# time", n, String(format: "%.1fs", Date().timeIntervalSince(t0))) }
            let clips = try await Analyzer.scan(dir).clips
            lap("scan")
            var d: Draft?
            var failed = 0
            var films: [Board] = []
            // `--only epic,vlog` leaves the other styles out, and `--times 10` pretends there is ten times the footage.
            let only = args.firstIndex(of: "--only").flatMap {
                args.count > $0 + 1 ? args[$0 + 1].split(separator: ",").map(String.init) : nil
            }
            let times = args.firstIndex(of: "--times").flatMap { args.count > $0 + 1 ? Int(args[$0 + 1]) : nil } ?? 1
            // `--seen <file>` keeps what was seen in the clips, so that the next check doesn't have to watch them.
            let seen = args.firstIndex(of: "--seen").flatMap {
                args.count > $0 + 1 ? URL(fileURLWithPath: args[$0 + 1]) : nil
            }
            if let seen {
                d = (try? Data(contentsOf: seen)).flatMap { try? PropertyListDecoder().decode(Footage.self, from: $0) }?
                    .draft(for: clips)
                if d == nil {
                    var s = Settings()
                    s.template = .vlog
                    s.length = 20
                    d = try await Pipeline.prepare(clips, s) { _ in }
                    let e = PropertyListEncoder()
                    e.outputFormat = .binary
                    try e.encode(Footage(d!)).write(to: seen)
                }
                lap("seen")
            }
            var all = clips
            if times > 1 {
                var s = Settings()
                s.template = .natural
                s.length = 20
                d = try await Pipeline.prepare(clips, s, known: d) { _ in }
                let info = d!.info
                for k in 1..<times {
                    for (i, x) in info.enumerated() {
                        var c = x
                        c.clip = Clip(
                            id: k * info.count + i, url: x.clip.url, duration: x.clip.duration, fps: x.clip.fps,
                            size: x.clip.size, transform: x.clip.transform, hasAudio: x.clip.hasAudio,
                            isHDR: x.clip.isHDR)
                        c.clip.made = x.clip.made.map { $0 + Double(k) * 1e6 }
                        d!.info.append(c)
                        all.append(c.clip)
                    }
                }
            }
            for secs in lengths {
                for t in Template.allCases where only?.contains(t.rawValue) ?? true {
                    var s = Settings()
                    s.template = t
                    s.length = secs
                    let first = d == nil
                    let t1 = Date()
                    d = try await Pipeline.prepare(all, s, known: d) { _ in }
                    if let b = d?.board, let k = args.firstIndex(of: "--sheet"), args.count > k + 1 {
                        try await sheet(
                            b,
                            URL(fileURLWithPath: args[k + 1]).appendingPathComponent("\(t.rawValue)-\(Int(secs)).jpg"))
                    }
                    if let b = d?.board {
                        print(
                            "# \(t.rawValue): \(b.slots.count) shots, \(timecode(b.cuts.last!)), from \(Set(b.slots.map(\.take.clip)).count) clips, \(b.poor) poor, repeats \(b.repeats.map { "\($0)" } ?? "none"), music joins",
                            b.score.parts.map { String(format: "%.1f-%.1f", $0.from, $0.to) },
                            String(format: "%.1fs", Date().timeIntervalSince(t1)), d?.note ?? "")
                    }
                    if first {
                        lap("analyze")
                        for c in d!.info {
                            let bad = c.frames.filter(\.bad).count * 100 / c.frames.count
                            print(
                                "#", c.clip.url.lastPathComponent, "bad \(bad)%",
                                String(
                                    format: "shade %.2f beauty %.2f", Action.middle(c.frames.map { Double($0.shade) }),
                                    Action.middle(c.frames.map { Double($0.beauty) })) + ";",
                                c.moments.map { String(format: "%@ %.1f", $0.kind.rawValue, $0.t) }.joined(
                                    separator: ", "))
                        }
                    }
                    show(d!.board!, t.rawValue)
                    films.append(d!.board!)
                }
            }
            if args.contains("--decide") {
                let all = films
                let sum = Meter()
                DispatchQueue.concurrentPerform(iterations: all.count) { k in
                    _ = sum.set(k, Double(all[k].s.template == .vlog ? vlogRules(all[k]) : decide(all[k])))
                }
                failed = Int(sum.set(-1, 0))
            }
            lap("choose")
            if failed > 0 { print("# FAILED", failed) }
            exit(failed > 0 ? 1 : 0)
        }
        dispatchMain()
    }
    /// `--keep-check <folder> <work folder>` checks that storyboards survive quitting, moved folders and damaged files.
    static func keepCheck(_ i: Int) -> Never {
        let dir = URL(fileURLWithPath: args[i + 1])
        let at = URL(fileURLWithPath: args[i + 2]).appendingPathComponent("keep-check")
        Task {
            do { exit(try await checkSaving(dir, at) > 0 ? 1 : 0) } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `--music-check` tries to land the drop of each soundtrack at many times and prints every join it makes.
    static func musicCheck(_: Int) -> Never {
        Task {
            let tracks = args.firstIndex(of: "--music").flatMap {
                args.count > $0 + 1 ? [URL(fileURLWithPath: args[$0 + 1])] : nil
            }
            for t in [Template.epic, .fast, .slow] {
                for secs in [20.0, 30, 45, 60] {
                    var s = Settings()
                    s.template = t
                    s.length = secs
                    s.customMusic = tracks?[0]
                    let reel = try await Music.reel(s, atLeast: secs - 3)
                    let parts = Music.fit(reel, to: secs)
                    let music = Score(reel, parts).pcm()
                    let beats = Music.beats(music)
                    let len = (music.seconds * 30).rounded() / 30
                    let cuts = Editor.cuts(s, beats: beats, total: len)
                    let d = Editor.drop(cuts, { music.rms($0, $1) }, len)
                    guard let d else {
                        print("# \(t.rawValue) \(Int(secs)): no drop")
                        continue
                    }
                    let first = Score(reel, parts, beats: beats, cuts: cuts, drop: d)
                    var none: [Int] = []
                    var costs: [Float] = []
                    var late = 0.0
                    for k in 0..<Int(len) {
                        let t1 = Date()
                        guard let x = first.landing(at: Double(k), of: len) else {
                            none.append(k)
                            continue
                        }
                        late = max(late, Date().timeIntervalSince(t1))
                        costs.append(x.seams)
                        if args.contains("-v") {
                            print(
                                "\(t.rawValue)|\(Int(secs))|\(k)|\(String(format: "%.2f|%.2f", x.drop, x.seams))|\(x.parts.map { String(format: "%.2f-%.2f", $0.from, $0.to) }.joined(separator: " "))"
                            )
                        }
                    }
                    print(
                        "# \(t.rawValue) \(Int(secs)): drop at \(String(format: "%.1f", cuts[d])), can't land at \(none), joins usual \(String(format: "%.2f, most %.2f, slowest %.0f ms", Action.middle(costs.map(Double.init)), costs.max() ?? 0, late * 1000))"
                    )
                }
            }
            exit(0)
        }
        dispatchMain()
    }
    /// `--releases <folder> --seen <file> --out <folder>` finds every instant an arrow is let go and draws the frames around it.
    static func releases(_ i: Int) -> Never {
        func arg(_ n: String) -> String? { args.firstIndex(of: n).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
        let dir = URL(fileURLWithPath: args[i + 1])
        let out = URL(fileURLWithPath: arg("--out") ?? NSTemporaryDirectory())
        Task {
            do {
                try await drawReleases(dir, seen: arg("--seen").map { URL(fileURLWithPath: $0) }, out: out)
                exit(0)
            } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `--steady` reads the music and lays out films many times over: the same settings must always give the same cuts.
    static func steady(_: Int) -> Never {
        Task {
            var wrong = 0
            for t in [Template.epic, .fast, .slow] {
                var s = Settings()
                s.template = t
                let u = t.track!.url!
                var all: [[Int]] = []
                for _ in 0..<3 {
                    all += await withTaskGroup(of: [Int].self) { g in
                        for _ in 0..<4 {
                            g.addTask {
                                guard let p = try? await PCM.load(u), let r = try? await Music.reel(s, atLeast: 42)
                                else {
                                    return [-1]
                                }
                                var out = [
                                    p.count, Music.song(p).pcm.count, r.beats.map { [$0.t, Double($0.s)] }.hashValue,
                                ]
                                for want in [20.0, 45, 60] {
                                    let parts = Music.fit(r, to: want)
                                    let score = Score(r, parts)
                                    let m = score.pcm()
                                    let b = Music.beats(m)
                                    out += [
                                        parts.map { [$0.from, $0.to] }.hashValue, m.l.hashValue,
                                        b.map { [$0.t, Double($0.s)] }.hashValue,
                                        Editor.cuts(s, beats: b, total: m.seconds).hashValue,
                                    ]
                                }
                                return out
                            }
                        }
                        return await g.reduce(into: [[Int]]()) { $0.append($1) }
                    }
                }
                let names =
                    ["read", "length", "beats"]
                    + ["20", "45", "60"].flatMap { n in ["parts", "music", "beats", "cuts"].map { n + " " + $0 } }
                let off = names.indices.filter { i in i > 0 && Set(all.map { $0.count > i ? $0[i] : -1 }).count > 1 }
                wrong += off.count
                print(
                    "       lasts",
                    Set(all.map { Double($0[0]) / PCM.rate * 30 }).sorted().map { String(format: "%.2f", $0) },
                    "pictures")
                print(
                    off.isEmpty ? "ok     " : "WRONG  ", t, "read \(all.count) times",
                    off.map { i in "\(names[i]): \(Set(all.map { $0.count > i ? $0[i] : -1 }).count) kinds" }.joined(
                        separator: ", "))
            }
            exit(wrong == 0 ? 0 : 1)
        }
        dispatchMain()
    }
    /// `--titles <clip> <logo> <picture>` draws every kind of title and end card.
    static func titles(_ i: Int) -> Never {
        Task {
            do {
                try await drawTitles(
                    URL(fileURLWithPath: args[i + 1]), logo: URL(fileURLWithPath: args[i + 2]),
                    out: URL(fileURLWithPath: args[i + 3]))
                exit(0)
            } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `--bends <folder> --seen <file>` checks shots that slow down for a moment.
    static func bends(_ i: Int) -> Never {
        let seen = args.firstIndex(of: "--seen").flatMap {
            args.count > $0 + 1 ? URL(fileURLWithPath: args[$0 + 1]) : nil
        }
        Task {
            do {
                try await checkBends(URL(fileURLWithPath: args[i + 1]), seen: seen)
                exit(0)
            } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `--speeds <folder> --seen <file> --out <folder>` makes a short video of one clip after another at every speed, and checks
    /// that it is as long as it should be and that slow motion doesn't show pictures twice.
    static func speeds(_ i: Int) -> Never {
        func arg(_ n: String) -> String? { args.firstIndex(of: n).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
        let dir = URL(fileURLWithPath: args[i + 1])
        let out = URL(fileURLWithPath: arg("--out") ?? NSTemporaryDirectory())
        let only = arg("--clips")?.split(separator: ",").map(String.init)
        let rates = arg("--rates")?.split(separator: ",").compactMap { Double($0) }
        Task {
            do {
                exit(
                    try await checkSpeeds(
                        dir, seen: arg("--seen").map { URL(fileURLWithPath: $0) }, out: out, only: only, rates: rates)
                        == 0
                        ? 0 : 1)
            } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `--preview <folder> [seconds]` makes a video and checks that the storyboard's preview shows the same pictures.
    static func preview(_ i: Int) -> Never {
        let dir = URL(fileURLWithPath: args[i + 1])
        let secs = args.count > i + 2 ? Double(args[i + 2]) ?? 12 : 12
        Task {
            do { exit(try await comparePreview(dir, secs) > 3 ? 1 : 0) } catch {
                print("FAILED", error as NSError)
                exit(1)
            }
        }
        dispatchMain()
    }
    /// `Arrowcut --run <folder> [template] [look] [seconds]` runs without a window, for testing.
    static func run(_ i: Int) -> Never {
        func arg(_ k: Int) -> String? { args.count > i + k ? args[i + k] : nil }
        var s = Settings()
        s.template = arg(2).flatMap(Template.init) ?? .epic
        s.look = arg(3).flatMap(Look.init) ?? .desert
        s.length = arg(4).flatMap(Double.init) ?? 45
        s.coloredClips = args.contains("--colored")
        s.namedCopies = !args.contains("--no-copies")
        s.fourK = args.contains("--4k")
        s.vertical = !args.contains("--wide")
        if let k = args.firstIndex(of: "--music"), args.count > k + 1 {
            s.customMusic = URL(fileURLWithPath: args[k + 1])
        }
        named(&s)
        if args.contains("--no-film") {
            s.landscape = false
            s.vertical = false
        }
        let set = s
        let dir = URL(fileURLWithPath: args[i + 1])
        let job = Task {
            let t0 = Date()
            nonisolated(unsafe) var last = -1
            do {
                let (clips, bad) = try await Analyzer.scan(dir)
                print("clips", clips.count, "unreadable", bad, String(format: "%.1fs", Date().timeIntervalSince(t0)))
                let o = try await Pipeline.run(clips, in: dir, set) { u in
                    let k = u.stage.rawValue * 10 + Int(u.part * 4)
                    if k != last {
                        last = k
                        print(
                            String(format: "%5.1fs", Date().timeIntervalSince(t0)), u.stage, Int(u.part * 100), u.detail
                        )
                    }
                }
                print(
                    "DONE", String(format: "%.1fs", Date().timeIntervalSince(t0)), o.folder.path, o.titles, o.warnings)
                exit(0)
            } catch {
                print("FAILED", error.localizedDescription)
                exit(1)
            }
        }
        if let k = args.firstIndex(of: "--cancel-after"), args.count > k + 1, let t = Double(args[k + 1]) {
            DispatchQueue.global().asyncAfter(deadline: .now() + t) {
                print("cancelling")
                job.cancel()
            }
        }
        dispatchMain()
    }
}
