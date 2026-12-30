import AVFoundation
import SwiftUI

/// Small pictures along each clip, about one a second.
@MainActor final class Tiles: ObservableObject {
    @Published private(set) var pics: [Int: [CGImage?]] = [:]
    private var order: [Int] = []
    static func count(_ d: Double) -> Int { max(1, min(90, Int(d.rounded(.up)))) }
    func clear() {
        pics = [:]
        order = []
    }
    /// The picture nearest to a moment, from those drawn so far.
    func near(_ clip: Int, _ p: Double) -> CGImage? {
        guard let all = pics[clip] else { return nil }
        let k = clamp(Int(p * Double(all.count)), 0, all.count - 1)
        if let im = all[k] { return im }
        for d in 1...3 { for i in [k - d, k + d] where all.indices.contains(i) { if let im = all[i] { return im } } }
        return nil
    }
    /// Draws a clip's pictures, those around `t` first.
    func load(_ clip: Int, _ c: ClipInfo, around t: Double, _ g: Grader) async {
        let n = Self.count(c.clip.duration)
        let step = c.clip.duration / Double(n)
        order.removeAll { $0 == clip }
        order.append(clip)
        if order.count > 8 { pics[order.removeFirst()] = nil }
        if pics[clip] == nil { pics[clip] = Array(repeating: nil, count: n) }
        let todo = pics[clip]!.indices.filter { pics[clip]![$0] == nil }.sorted {
            abs((Double($0) + 0.5) * step - t) < abs((Double($1) + 0.5) * step - t)
        }
        guard !todo.isEmpty else { return }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: c.clip.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        let slack = CMTime(seconds: step / 2, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = slack
        gen.requestedTimeToleranceAfter = slack
        let gamma = c.gamma
        var batch: [(Int, CGImage)] = []
        func hand() {
            for (k, im) in batch where pics[clip]?.indices.contains(k) == true { pics[clip]![k] = im }
            batch = []
        }
        for await r in gen.images(for: todo.map { CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600) })
        {
            if Task.isCancelled {
                gen.cancelAllCGImageGeneration()
                break
            }
            guard let im = try? r.image else { continue }
            let k = clamp(Int(r.requestedTime.seconds / step), 0, n - 1)
            if let small = await Task.detached(priority: .userInitiated, operation: { Self.color(im, gamma, g) }).value
            {
                batch.append((k, small))
            }
            if batch.count >= 6 { hand() }
        }
        hand()
    }
    nonisolated private static func color(_ im: CGImage, _ gamma: Double, _ g: Grader) -> CGImage? {
        let o = g.apply(
            Renderer.reframe(CIImage(cgImage: im), 176, 99, center: CGPoint(x: 0.5, y: 0.5), zoom: 1), gamma: gamma)
        return Grader.context.createCGImage(o, from: o.extent, format: .RGBA8, colorSpace: Grader.space)
    }
}

/// How the cards of the film are laid out. Two rows fit; longer films scroll.
struct CardGrid: Equatable {
    static let gap = 8.0
    let n: Int, cols: Int, rows: Int, w: Double, h: Double, height: Double, most: Double
    init(_ n: Int, width: Double, roomy: Bool) {
        self.n = n
        cols = max(1, Int((width + Self.gap) / (118 + Self.gap)))
        w = (width - Self.gap * Double(cols - 1)) / Double(cols)
        h = w * 9 / 16
        rows = max(1, (n + cols - 1) / cols)
        let all = Double(rows)
        let shown = rows > 2 ? (roomy ? 2.5 : 1.6) : all
        height = shown * h + Self.gap * (shown.rounded(.up) - 1)
        most = max(0, all * (h + Self.gap) - Self.gap - height)
    }
    /// The middle of a card, `top` scrolled away.
    func middle(_ i: Int, _ top: Double) -> CGPoint {
        CGPoint(
            x: (Double(i % cols) + 0.5) * (w + Self.gap) - Self.gap / 2,
            y: (Double(i / cols) + 0.5) * (h + Self.gap) - Self.gap / 2 - top)
    }
    func place(_ p: CGPoint, _ top: Double) -> Int {
        let col = clamp(Int((p.x + Self.gap / 2) / (w + Self.gap)), 0, cols - 1)
        let row = clamp(Int((p.y + top + Self.gap / 2) / (h + Self.gap)), 0, rows - 1)
        return min(row * cols + col, n - 1)
    }
}

/// A clip on its way from the library to the film. Views only redraw for what they use of it.
@MainActor @Observable final class Carry {
    private(set) var take: Take?
    private(set) var at = CGPoint.zero  // the pointer
    private(set) var gap: Int?  // where it would go if let go now
    private(set) var landing = false
    // The cards, as they are on screen.
    @ObservationIgnored var grid: CardGrid?
    @ObservationIgnored var box = CGRect.zero
    @ObservationIgnored var top = 0.0
    func lift(_ t: Take, _ p: CGPoint) {
        at = p
        withAnimation(.snappy(duration: 0.2)) {
            take = t
            landing = false
            gap = nil
        }
    }
    func move(_ p: CGPoint) {
        guard take != nil, !landing else { return }
        at = p
        aim()
    }
    func aim() {
        guard take != nil, !landing, let g = grid else { return }
        let q = CGPoint(x: at.x - box.minX, y: at.y - box.minY)
        let near = box.insetBy(dx: -g.w / 2, dy: -g.h / 2).contains(at)
        let k = near ? g.place(q, top) : nil
        if k != gap { withAnimation(.snappy(duration: 0.22)) { gap = k } }
    }
    /// Lets go. Returns the clip and its place if it was over the film.
    func drop() -> (Take, Int)? {
        guard let take, !landing, let k = gap, let g = grid else {
            cancel()
            return nil
        }
        landing = true
        let m = g.middle(k, top)
        withAnimation(.snappy(duration: 0.18)) { at = CGPoint(x: m.x + box.minX, y: m.y + box.minY) }
        return (take, k)
    }
    func cancel() { withAnimation(.snappy(duration: 0.2)) { clear() } }
    func clear() {
        take = nil
        gap = nil
        landing = false
    }
}

/// The clip under the pointer while it is carried.
struct Ghost: View {
    @ObservedObject var b: BoardModel
    let carry: Carry
    var body: some View {
        if let t = carry.take, let g = carry.grid {
            Color.clear.overlay { Pic(cg: b.faces[t] ?? b.covers[t.clip]) }.overlay(alignment: .bottomTrailing) {
                Chip(String(format: "%.1f s", t.len / t.speed)).padding(5)
            }
            .frame(width: g.w, height: g.h).clipShape(.rect(cornerRadius: 8)).overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Ink.hot, lineWidth: 2.5)
            }
            .scaleEffect(carry.landing ? 1 : 1.08).shadow(color: .black.opacity(0.6), radius: 14, y: 6).position(
                carry.at
            ).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct Chip: View {
    let t: String
    init(_ t: String) { self.t = t }
    var body: some View {
        Text(t).font(.system(size: 10, weight: .semibold)).monospacedDigit().padding(.horizontal, 4).background(
            .black.opacity(0.65), in: .rect(cornerRadius: 3))
    }
}

// MARK: Library

/// Every clip in the folder, to watch, cut and drag into the film.
struct Library: View {
    @ObservedObject var b: BoardModel
    var body: some View {
        let used = Dictionary(grouping: b.board.slots, by: \.take.clip).mapValues(\.count)
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 12) {
                ForEach(b.board.info.indices, id: \.self) { c in
                    LibraryCard(b: b, clip: c, used: used[c] ?? 0, on: b.cut.slot == nil && b.cut.clip == c)
                }
            }
        }.scrollIndicators(.never)
    }
}

private struct LibraryCard: View {
    @ObservedObject var b: BoardModel
    let clip: Int, used: Int, on: Bool
    @State private var over = false
    @State private var dropped = false  // the rest of this drag does nothing
    @GestureState private var held = false  // goes back to false however a drag ends
    var body: some View {
        let c = b.board.info[clip].clip
        let name = c.url.deletingPathExtension().lastPathComponent
        let out = b.board.skipped.contains(clip)
        Button {
            b.browse(clip)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { Pic(cg: b.covers[clip]) }
                    .overlay(alignment: .bottomTrailing) { Chip(timecode(c.duration)).padding(5) }
                    .overlay(alignment: .bottomLeading) {
                        if used > 0 { Chip(used == 1 ? "1 shot" : "\(used) shots").padding(5) }
                    }
                    .clipShape(.rect(cornerRadius: 8)).overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(
                            on ? Ink.hot : .white.opacity(over ? 0.7 : 0), lineWidth: on ? 2.5 : 1.5)
                    }
                HStack(spacing: 4) {
                    if out { Image(systemName: "eye.slash") }
                    Text(name).lineLimit(1).truncationMode(.middle)
                }.font(.system(size: 11)).foregroundStyle(on ? Ink.text : Ink.dim)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { over = $0 }.help(
            "\(c.url.lastPathComponent)\nClick to watch and cut it, drag it into the film"
        )
        .highPriorityGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("board"))
                .updating($held) { _, h, _ in h = true }
                .onChanged { d in
                    if dropped { return }
                    if b.carry.take == nil {
                        guard !b.busy else {
                            dropped = true
                            return
                        }
                        b.lift(clip, d.location)
                    }
                    b.carry.move(d.location)
                }
                .onEnded { _ in
                    defer { dropped = false }
                    if !dropped { b.letGo() }
                }
        )
        // The system can break a drag off, when another window takes over for example.
        .onChange(of: held) {
            if !held {
                dropped = false
                if b.carry.take != nil, !b.carry.landing { b.carry.cancel() }
            }
        }
        .onChange(of: b.carry.take == nil) { if b.carry.take == nil, held { dropped = true } }  // Escape
        .accessibilityLabel("\(name), \(timecode(c.duration))\(used > 0 ? ", \(used) in the film" : "")")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityAction(named: "Add to Film") {
            b.browse(clip, play: false)
            b.add()
        }
    }
}
