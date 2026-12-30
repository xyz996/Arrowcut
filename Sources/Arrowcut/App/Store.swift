import CoreGraphics
import Foundation
import ImageIO

/// What a clip is recognised by, even after the folder or the clip was moved or renamed.
struct Tag: Codable, Hashable, Sendable {
    var path: String  // inside the footage folder
    var size: Int, duration: Double
    private var name: String { (path as NSString).lastPathComponent }

    /// Finds the same clips in another list: old place to new place.
    static func match(_ old: [Tag], _ new: [Tag]) -> [Int: Int] {
        var out: [Int: Int] = [:]
        var free = Set(new.indices)
        func pass(_ same: (Tag, Tag) -> Bool) {
            for i in old.indices where out[i] == nil {
                if let j = free.filter({
                    old[i].size == new[$0].size && abs(old[i].duration - new[$0].duration) < 0.02
                        && same(old[i], new[$0])
                }).min() {
                    out[i] = j
                    free.remove(j)
                }
            }
        }
        pass { $0.path == $1.path }
        pass { $0.name == $1.name }
        pass { _, _ in true }
        return out
    }
}
extension ClipInfo { var tag: Tag { clip.tag } }

/// A storyboard as it is written to disk.
struct Saved: Codable, Sendable {
    var version = 1
    var clips: [Tag]  // the footage the numbers in it refer to
    var music: Score.Base?
    var now: Step, past: [Step]
    var note: String?, edited: Bool
    /// How many steps back are kept. Long films have big steps.
    static func steps(_ shots: Int) -> Int { clamp(3000 / max(1, shots), 10, 60) }
}

/// Everything that is remembered about one footage folder. The storyboards themselves are in files of their own.
struct Project: Codable, Identifiable, Sendable {
    /// A storyboard: one for each style, length and soundtrack.
    struct Film: Codable, Identifiable, Sendable {
        var id: String, s: Settings, music: Data?  // a bookmark of the user's own track
        var shots: Int, seconds: Double, used: Date, edited: Bool
    }
    var version = 1
    var id: String, path: String, mark: Data?  // a bookmark finds the folder again after it was moved
    var clips: [Tag] = [], films: [Film] = []
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { url.lastPathComponent }
    var last: Film? { films.max { $0.used < $1.used } }

    init(_ dir: URL) {
        id = UUID().uuidString
        path = dir.standardizedFileURL.path
        mark = try? dir.bookmarkData()
    }
    /// The folder is somewhere else now, or a track of the user's own is.
    mutating func moved(to dir: URL) {
        if path != dir.standardizedFileURL.path {
            path = dir.standardizedFileURL.path
            mark = try? dir.bookmarkData()
        }
        for i in films.indices {
            if let m = films[i].s.customMusic, !Store.exists(m), let u = Store.follow(films[i].music) {
                films[i].s.customMusic = u
            }
        }
    }
    /// The storyboard for these settings. A track of the user's own may have been moved and chosen again.
    func film(for s: Settings) -> Film? {
        films.first { f in
            f.s.alike(s)
                && (f.s.customMusic == s.customMusic
                    || f.s.customMusic != nil && f.s.customMusic!.lastPathComponent == s.customMusic?.lastPathComponent
                        && !FileManager.default.fileExists(atPath: f.s.customMusic!.path))
        }
    }
}

/// What was seen in the footage, so that it is only watched once.
struct Footage: Codable, Sendable {
    /// Goes up whenever the clips are watched or judged in another way. Older files are then left aside.
    static let version = 1
    struct Seen: Codable, Sendable {
        var frames: [FrameInfo], gamma: Double, words: [String], sure: [Float], name: String, moments: [Moment],
            riding: Bool, talk: [Part]?
    }
    var version = Footage.version
    var clips: [Tag], seen: [Seen], failed: [Tag]
    var which: [Int32], prints: Data  // the pictures' prints are big and mostly come in twos, so each is kept once
    var width: Int

    init(_ d: Draft) {
        clips = d.info.map(\.tag)
        failed = d.failed.map(\.tag)
        which = []
        prints = Data()
        width = d.info.lazy.flatMap(\.frames).map(\.print.count).first { $0 > 0 } ?? 0
        seen = d.info.map { c in
            Seen(
                frames: c.frames, gamma: c.gamma, words: c.labels.map(\.0), sure: c.labels.map(\.1), name: c.name,
                moments: c.moments, riding: c.riding, talk: c.talk)
        }
        var last: [Float]?
        var n: Int32 = -1
        for f in d.info.lazy.flatMap(\.frames) {
            if f.print.count != width || width == 0 {
                which.append(-1)
                continue
            }
            if f.print != last {
                last = f.print
                n += 1
                f.print.withUnsafeBytes { prints.append(contentsOf: $0) }
            }
            which.append(n)
        }
    }
    /// What is known about these clips. Those that aren't in here still have to be watched.
    func draft(for all: [Clip]) -> Draft? {
        guard version == Self.version, clips.count == seen.count, which.count == seen.map(\.frames.count).reduce(0, +),
            prints.count == Int((which.max() ?? -1) + 1) * width * 4,
            seen.allSatisfy({ !$0.frames.isEmpty && $0.words.count == $0.sure.count })
        else { return nil }
        let all = all.sorted { $0.id < $1.id }
        let map = Tag.match(clips, all.map(\.tag))
        var d = Draft(info: [])
        var k = 0
        prints.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for (i, x) in seen.enumerated() {
                defer { k += x.frames.count }
                guard let j = map[i] else { continue }
                var f = x.frames
                for n in f.indices {
                    let w = Int(which[k + n])
                    f[n].print =
                        w < 0
                        ? []
                        : [Float](unsafeUninitializedCapacity: width) { b, c in
                            UnsafeMutableRawBufferPointer(b).copyMemory(
                                from: UnsafeRawBufferPointer(rebasing: p[(w * width * 4)..<((w + 1) * width * 4)]))
                            c = width
                        }
                }
                d.info.append(
                    ClipInfo(
                        clip: all[j], frames: f, gamma: x.gamma, labels: Array(zip(x.words, x.sure)), name: x.name,
                        moments: x.moments, riding: x.riding, talk: x.talk))
            }
        }
        d.info.sort { $0.clip.id < $1.clip.id }
        let rest = d.fresh(all)
        d.failed = Tag.match(failed, rest.map(\.tag)).values.sorted().map { rest[$0] }
        return d
    }
}

/// Keeps the storyboards in the user's Library, out of the way of the footage. Everything is written in order, away
/// from the screen, and each file is replaced in one go, so a crash can't leave half a storyboard behind.
final class Store: @unchecked Sendable {
    let root: URL
    private let line = DispatchQueue(label: "arrowcut.store", qos: .userInitiated), lock = NSLock()
    private var waiting: [String: @Sendable () throws -> Void] = [:], order: [String] = [],
        failed: [String: String] = [:]
    /// Told on the main thread whether the last change is safe on disk.
    var done: (@MainActor (String?) -> Void)?

    init(_ u: URL) { root = u }
    static func usual() -> Store {
        let a = CommandLine.arguments
        func after(_ n: String) -> URL? {
            a.firstIndex(of: n).flatMap { a.count > $0 + 1 ? URL(fileURLWithPath: a[$0 + 1]) : nil }
        }
        // A test must not touch the storyboards of the person who works here.
        if let u = after("--store") { return Store(u) }
        if let u = after("--snap") {
            let t = u.appendingPathComponent("store-for-this-test")
            try? FileManager.default.removeItem(at: t)
            return Store(t)
        }
        return Store(URL.applicationSupportDirectory.appendingPathComponent("Arrowcut"))
    }
    private func place(_ p: String) -> URL { root.appendingPathComponent(p, isDirectory: true) }

    // MARK: Writing

    /// Adds a file to be written. If an older version of it is still waiting, only the new one is.
    private func write(_ name: String, _ f: @escaping @Sendable () throws -> Data?) {
        let u = root.appendingPathComponent(name)
        lock.withLock {
            if waiting[name] == nil { order.append(name) }
            waiting[name] = {
                guard let d = try f() else { return }
                try FileManager.default.createDirectory(
                    at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: u, options: .atomic)
            }
        }
        line.async { self.next() }
    }
    private func next() {
        let next: (String, @Sendable () throws -> Void)? = lock.withLock {
            order.isEmpty ? nil : { n in (n, waiting.removeValue(forKey: n)!) }(order.removeFirst())
        }
        guard let (name, job) = next else { return }
        var wrong: String?
        do { try job() } catch { wrong = Self.why(error) }
        let (e, last) = lock.withLock {
            failed[name] = wrong
            return (trouble, order.isEmpty)
        }
        if last || e != nil, let done { Task { @MainActor in done(e) } }
    }
    private static func why(_ e: any Error) -> String {
        switch (e as? CocoaError)?.code {
        case .fileWriteOutOfSpace?: "this Mac's disk is full"
        case .fileWriteNoPermission?, .fileWriteVolumeReadOnly?:
            "macOS doesn't let Arrowcut write to its folder in your Library"
        default: e.localizedDescription
        }
    }
    private var trouble: String? { failed.values.first }
    /// Waits until everything is on disk and returns what went wrong, if anything did.
    @discardableResult func flush() -> String? {
        line.sync {}
        return lock.withLock { trouble }
    }

    func save(_ p: Project, _ f: Project.Film, _ x: Saved, face: CGImage?) {
        write("\(p.id)/\(f.id).json") { try JSONEncoder().encode(x) }
        if let face { write("\(p.id)/picture.jpg") { Analyzer.jpeg(face, quality: 0.8) } }
        write("\(p.id)/about.json") { try JSONEncoder().encode(p) }
    }
    /// What the user calls themselves in every film.
    struct Me: Codable, Equatable { var name = "", line = "", ending = false, logo: String? }
    var me: Me? {
        flush()
        return (try? Data(contentsOf: root.appendingPathComponent("me.json"))).flatMap {
            try? JSONDecoder().decode(Me.self, from: $0)
        }
    }
    func save(_ s: Settings) {
        let m = Me(name: s.name, line: s.line, ending: s.ending, logo: s.logo?.lastPathComponent)
        write("me.json") { try JSONEncoder().encode(m) }
    }
    /// Keeps a copy of a logo under a name of its own, so films made with an older one still have theirs.
    func logo(_ u: URL) throws -> URL {
        guard let d = Logo.png(u) else {
            throw AppError("“\(u.lastPathComponent)” can't be read as a picture. Choose a PNG, JPEG or PDF file.")
        }
        let to = root.appendingPathComponent("logos/\(UUID().uuidString.prefix(8)).png")
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: to, options: .atomic)
        return to
    }
    func logo(named n: String?) -> URL? {
        n.map { root.appendingPathComponent("logos/\($0)") }.flatMap { Self.exists($0) ? $0 : nil }
    }
    func save(_ p: Project, _ d: Draft) {
        write("\(p.id)/footage.plist") {
            let e = PropertyListEncoder()
            e.outputFormat = .binary
            return try e.encode(Footage(d))
        }
    }
    /// Forgets a folder's storyboards. The footage and the finished videos aren't touched.
    func forget(_ p: Project) {
        flush()
        lock.withLock { failed = failed.filter { !$0.key.hasPrefix(p.id) } }
        try? FileManager.default.removeItem(at: place(p.id))
    }

    // MARK: Reading

    func projects() -> [Project] {
        flush()
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            (try? Data(contentsOf: d.appendingPathComponent("about.json"))).flatMap {
                try? JSONDecoder().decode(Project.self, from: $0)
            }
        }
        .filter { p in p.last != nil && UUID(uuidString: p.id) != nil }.sorted { $0.last!.used > $1.last!.used }
    }
    func picture(_ p: Project) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(place(p.id).appendingPathComponent("picture.jpg") as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }
    func load(_ p: Project, _ f: Project.Film) throws -> Saved {
        flush()
        do {
            return try JSONDecoder().decode(
                Saved.self, from: Data(contentsOf: place(p.id).appendingPathComponent("\(f.id).json")))
        } catch { throw AppError("The saved storyboard can't be read. Press Start Over to make a new one.") }
    }
    func footage(_ p: Project, for clips: [Clip]) -> Draft? {
        flush()
        return (try? Data(contentsOf: place(p.id).appendingPathComponent("footage.plist"))).flatMap {
            try? PropertyListDecoder().decode(Footage.self, from: $0)
        }?.draft(for: clips)
    }

    /// Where the folder is now, if it can be reached.
    static func find(_ p: Project) -> URL? { exists(p.url) ? p.url : follow(p.mark) }
    static func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }
    /// Where something is that was moved or renamed. What is in the Trash counts as gone.
    static func follow(_ mark: Data?) -> URL? {
        var old = false
        guard let mark,
            let u = try? URL(
                resolvingBookmarkData: mark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                bookmarkDataIsStale: &old), exists(u), !u.pathComponents.contains(".Trash"),
            !u.pathComponents.contains(".Trashes")
        else { return nil }
        return u
    }
    /// The project this folder belongs to: the one saved for it, or one whose folder was there before it was moved.
    func project(for dir: URL, _ clips: [Clip]) -> Project? {
        let tags = clips.map(\.tag)
        let here = dir.standardizedFileURL.path
        let all = projects()
        func alike(_ p: Project) -> Int { Tag.match(p.clips, tags).count }
        if let p = all.first(where: { $0.path == here && alike($0) > 0 }) { return p }
        return all.first { p in !Self.exists(p.url) && alike(p) * 2 >= p.clips.count && alike(p) > 0 }
    }
}
