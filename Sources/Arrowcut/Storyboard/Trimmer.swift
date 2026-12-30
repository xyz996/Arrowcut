import AVFoundation
import SwiftUI

/// A piece of a clip on the cutting bar: a shot of the film, or something from the library that isn't in it yet.
struct Piece: Equatable {
    var clip: Int, a: Double, b: Double, speed: Double
    var hit: Double?  // the moment it slows down for; it runs as filmed before and after
    var slot: Int?  // the shot's id
    var length: Double { hit.map { Bend.film(b - $0) - Bend.film(a - $0) } ?? (b - a) / speed }  // on screen
    var slotted: Bool { slot != nil }
    init(_ t: Take, slot: Int? = nil) {
        clip = t.clip
        a = t.a
        b = t.a + t.len
        speed = t.hit == nil ? t.speed : 1
        hit = t.hit
        self.slot = slot
    }
}

/// Minutes, seconds and hundredths, as shown on the cutting bar.
func clock(_ s: Double) -> String {
    let h = Int((max(0, s) * 100).rounded())
    return String(format: "%d:%02d.%02d", h / 6000, h / 100 % 60, h % 100)
}
/// Reads "1:02.5", "62.5" or "62,5".
func seconds(_ t: String) -> Double? {
    let p = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(
        separator: ":", omittingEmptySubsequences: false
    ).map { Double($0) }
    guard (1...3).contains(p.count), p.allSatisfy({ $0 != nil && $0! >= 0 && $0!.isFinite }) else { return nil }
    return p.reduce(0) { $0 * 60 + $1! }
}

// MARK: Cutting

/// The whole clip as a strip of pictures, with a handle where the shot starts and one where it ends.
struct Trimmer: View {
    @ObservedObject var b: BoardModel
    var body: some View {
        let p = b.cut
        let c = b.board.info[p.clip]
        let long = c.clip.duration
        HStack(alignment: .top, spacing: 14) {
            TimeBox(b: b, title: "From", value: p.a) { t in
                b.set(from: t)
            } step: {
                b.nudge(from: $0)
            }
            TrimStrip(b: b, tiles: b.tiles, long: long)
            TimeBox(b: b, title: "To", value: p.b) { t in
                b.set(to: t)
            } step: {
                b.nudge(to: $0)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Length").font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                Text(String(format: "%.2f s", p.length)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .frame(height: 28)
            }.frame(width: 54, alignment: .leading).accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 5) {
                Text("Speed").font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                SpeedMenu(b: b)
            }
            if p.slot == nil {
                Button {
                    b.add()
                } label: {
                    Label("Add to Film", systemImage: "plus")
                }.buttonStyle(AddButton()).padding(.top, 14).disabled(b.busy).help(
                    "Put this piece after the selected shot (A)")
            }
        }.frame(height: 60, alignment: .top)
    }
}

/// Slow motion or time-lapse for this shot alone.
private struct SpeedMenu: View {
    @ObservedObject var b: BoardModel
    var body: some View {
        let bent = b.cut.hit != nil
        let v = bent ? Bend.slow : b.cut.speed
        let can = b.board.speeds(b.cut.clip)
        Menu {
            SwiftUI.Section("Slow motion for a moment") {
                Button {
                    b.release()
                } label: {
                    Text("On the Release")
                }
                Button {
                    b.slow(at: b.now)
                } label: {
                    Text("At the Picture on Screen")
                }
            }
            Picker(
                "Slow motion",
                selection: Binding(get: { b.cut.hit == nil ? b.cut.speed : 0 }, set: { b.set(speed: $0) })
            ) { ForEach(Pace.slow, id: \.self) { Text(Pace.name($0)).tag($0) } }.pickerStyle(.inline)
            Picker(
                "As filmed", selection: Binding(get: { b.cut.hit == nil ? b.cut.speed : 0 }, set: { b.set(speed: $0) })
            ) { Text("Normal").tag(1.0) }.pickerStyle(.inline)
            if can.contains(where: { $0 > 1 }) {
                Picker(
                    "Time-lapse",
                    selection: Binding(get: { b.cut.hit == nil ? b.cut.speed : 0 }, set: { b.set(speed: $0) })
                ) { ForEach(can.filter { $0 > 1 }, id: \.self) { Text(Pace.name($0)).tag($0) } }.pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: v < 1 ? "tortoise.fill" : v > 1 ? "hare.fill" : "gauge.with.dots.needle.50percent")
                    .font(.system(size: 11)).foregroundStyle(v == 1 ? Ink.dim : Ink.hot)
                Text(bent ? Pace.bent : v == 1 ? "Normal" : Pace.sign(v))
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.dim)
            }.font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).frame(width: 128, height: 28).background(
                    Ink.raised, in: .rect(cornerRadius: 7)
                ).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(b.busy)
        .help("Run this shot in slow motion or as a time-lapse").accessibilityLabel("Speed").accessibilityValue(
            bent ? Pace.bent : Pace.name(v))
    }
}

private struct AddButton: ButtonStyle {
    @Environment(\.isEnabled) var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).frame(height: 36).fixedSize()
            .foregroundStyle(Color.black.opacity(0.88)).background(
                Ink.hot.opacity(on ? (c.isPressed ? 0.8 : 1) : 0.35), in: .capsule
            ).contentShape(.capsule)
    }
}

/// A time to type or to step through in tenths of a second.
private struct TimeBox: View {
    @ObservedObject var b: BoardModel
    let title: String, value: Double, set: (Double) -> Void, step: (Double) -> Void
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
            HStack(spacing: 0) {
                arrow("chevron.left", "\(title) a tenth of a second earlier", -0.1)
                if editing {
                    TextField(title, text: $text).textFieldStyle(.plain).multilineTextAlignment(.center).focused($focus)
                        .onSubmit { end(true) }.onExitCommand { end(false) }
                        .onChange(of: focus) { if !focus, editing { end(true) } }.onAppear { focus = true }
                } else {
                    Button {
                        b.preview.pause()
                        b.viewer.pause()
                        text = clock(value)
                        b.typing = true
                        editing = true
                    } label: {
                        Text(clock(value)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
                    }.buttonStyle(.plain).help("Click to type a time, such as 0:05.5")
                }
                arrow("chevron.right", "\(title) a tenth of a second later", 0.1)
            }.font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 104, height: 28).background(
                Ink.raised, in: .rect(cornerRadius: 7))
        }
        // What was being typed was meant for the piece that was there before.
        .onChange(of: b.cut) { end(false) }
        .accessibilityElement(children: .contain).onDisappear { if editing { b.typing = false } }
    }
    private func end(_ keep: Bool) {
        guard editing else { return }
        editing = false
        b.typing = false
        if keep, let t = seconds(text), abs(t - value) > 0.004 { set(t) }
    }
    private func arrow(_ icon: String, _ help: String, _ d: Double) -> some View {
        Button {
            step(d)
        } label: {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.dim).frame(
                width: 22, height: 28
            ).contentShape(.rect)
        }.buttonStyle(.plain).buttonRepeatBehavior(.enabled).help(help).accessibilityLabel(help)
    }
}

/// The strip itself. Long clips are wider than the window and scroll; the thin bar below always shows the whole clip.
private struct TrimStrip: View {
    @ObservedObject var b: BoardModel
    @ObservedObject var tiles: Tiles
    let long: Double
    private enum Grip { case from, to, inside, outside }
    private struct Hold {
        let grip: Grip, start: Piece, left: Double
        var x: Double, moved = false
    }
    @State private var hold: Hold?
    @State private var off = false  // the rest of this drag does nothing
    @GestureState private var held = false
    @State private var scroll = ScrollPosition(edge: .leading)
    @State private var left = 0.0  // how far it is scrolled
    @State private var basis = 0.0  // the length that decides how far it is zoomed in
    @State private var width = 0.0
    private let bar = 10.0
    private struct Key: Equatable { let clip: Int, slot: Int?, speed: Double }

    private var scale: Double { width <= 0 ? 1 : max(width / long, min(46, width / max(0.1, basis * 1.3))) }
    var body: some View {
        let p = b.cut
        let k = scale
        let whole = long * k
        let key = Key(clip: p.clip, slot: p.slot, speed: p.speed)
        VStack(spacing: 5) {
            ScrollView(.horizontal) {
                Film(
                    tiles: tiles, clip: p.clip, cover: b.covers[p.clip],
                    stamp: b.tiles.pics[p.clip]?.count(where: { $0 != nil }) ?? 0
                ).frame(width: max(1, whole), height: 48)
                    .overlay(alignment: .topLeading) { Marks(b: b, scale: k, height: 48) }
                    .overlay(alignment: .topLeading) { frame(p, k) }
                    .overlay(alignment: .topLeading) { Head(b: b, film: b.preview, viewer: b.viewer, scale: k) }
            }
            .scrollIndicators(.never).scrollPosition($scroll).onScrollGeometryChange(for: Double.self) {
                $0.contentOffset.x
            } action: {
                left = $1
                if let h = hold { pull(h.x, k) }
            }
            .clipShape(.rect(cornerRadius: 7)).contentShape(.rect)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($held) { _, h, _ in h = true }
                    .onChanged { d in
                        if off { return }
                        if hold == nil {
                            guard !b.busy else {
                                off = true
                                return
                            }
                            hold = Hold(
                                grip: grip(d.startLocation.x + left, k), start: b.cut, left: left, x: d.startLocation.x)
                        }
                        if abs(d.translation.width) > 2 { hold?.moved = true }
                        hold?.x = d.location.x
                        pull(d.location.x, k, from: d.startLocation.x)
                    }
                    .onEnded { d in
                        defer {
                            off = false
                            hold = nil
                        }
                        guard let h = hold else { return }
                        if h.grip == .inside, !h.moved {
                            b.look(at: (d.location.x + left) / k)
                        } else if h.grip != .outside, h.moved {
                            b.finish()
                        }
                    }
            )
            .onChange(of: held) {
                if !held {
                    off = false
                    if let h = hold {
                        hold = nil
                        b.put(h.start)
                    }
                }
            }  // broken off by the system
            .help(
                "Drag the ends to choose where the shot starts and ends, or the middle to show another part. Click anywhere to look at it. White dots are key moments"
            )
            .frame(height: 48)
            Overview(b: b, long: long, left: left / max(1, whole), part: width / max(1, whole)) { x in
                scroll.scrollTo(x: clamp(x * whole - width / 2, 0, max(0, whole - width)))
            }.frame(height: 7)
        }
        .onGeometryChange(for: Double.self) {
            $0.size.width
        } action: {
            width = $0
            Task { center() }
        }
        .onChange(of: key, initial: true) {
            basis = p.b - p.a
            Task { center() }
        }
        .task(id: Load(clip: p.clip, turn: b.style)) {
            // While the film runs by, only draw a strip that stays for a moment.
            if b.rolling { try? await Task.sleep(for: .seconds(1.6)) }
            if !Task.isCancelled {
                await tiles.load(p.clip, b.board.info[p.clip], around: (p.a + p.b) / 2, Grader(b.s.look, b.s.strength))
            }
        }
        // Held near an edge, a long clip scrolls on.
        .task(id: hold != nil) {
            while let h = hold, !Task.isCancelled {
                let v = h.moved && whole > width + 1 ? (h.x < 24 ? -6.0 : h.x > width - 24 ? 6 : 0) : 0
                let to = clamp(left + v, 0, max(0, whole - width))
                if v != 0, to != left { scroll.scrollTo(x: to) }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Part of the clip that is shown")
        .accessibilityValue("From \(clock(p.a)) to \(clock(p.b)) of \(clock(long))")
    }
    private struct Load: Equatable { let clip: Int, turn: Int }
    private func center() {
        let k = scale
        let p = b.cut
        scroll.scrollTo(x: clamp((p.a + p.b) / 2 * k - width / 2, 0, max(0, long * k - width)))
    }
    private func grip(_ x: Double, _ k: Double) -> Grip {
        let xa = b.cut.a * k
        let xb = b.cut.b * k
        let inner = min(5, (xb - xa) / 3)
        if x > xa - bar - 4, x < xa + inner { return .from }
        if x > xb - inner, x < xb + bar + 4 { return .to }
        return x >= xa && x <= xb ? .inside : .outside
    }
    /// Follows the pointer with whatever is held.
    private func pull(_ x: Double, _ k: Double, from x0: Double? = nil) {
        guard let h = hold else { return }
        if h.grip == .outside {
            b.look(at: (x + left) / k)
            return
        }
        guard h.moved else { return }
        let by = (x - (x0 ?? origin) + left - h.left) / k
        if let x0 { origin = x0 }
        switch h.grip {
        case .from: b.drag(h.start, from: by)
        case .to: b.drag(h.start, to: by)
        default: b.drag(h.start, both: by)
        }
    }
    @State private var origin = 0.0
    /// The chosen piece: bright between two handles, the rest dimmed.
    private func frame(_ p: Piece, _ k: Double) -> some View {
        let xa = p.a * k
        let w = max(1, (p.b - p.a) * k)
        let all = long * k
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(0.55).frame(width: max(0, xa))
            Color.black.opacity(0.55).frame(width: max(0, all - xa - w)).offset(x: xa + w)
            UnevenRoundedRectangle(cornerRadii: .init(topLeading: 6, bottomLeading: 6)).fill(Ink.hot).frame(width: bar)
                .overlay { grab }.offset(x: xa - bar).pointerStyle(.frameResize(position: .leading))
            UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 6, topTrailing: 6)).fill(Ink.hot).frame(
                width: bar
            ).overlay { grab }.offset(x: xa + w).pointerStyle(.frameResize(position: .trailing))
            if let x = p.hit {
                Image(systemName: "tortoise.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(
                    .black.opacity(0.88)
                ).padding(.horizontal, 5).frame(height: 17).background(Ink.hot, in: .capsule).frame(width: 40).overlay(
                    alignment: .bottom
                ) { Ink.hot.frame(width: 2, height: 31).offset(y: 31) }.offset(x: x * k - 20).allowsHitTesting(false)
            }
            Color.clear.contentShape(.rect).frame(width: w).overlay(alignment: .top) { Ink.hot.frame(height: 2.5) }
                .overlay(alignment: .bottom) { Ink.hot.frame(height: 2.5) }.offset(x: xa).pointerStyle(.grabIdle)
        }.frame(width: max(1, all), height: 48, alignment: .topLeading)
    }
    private var grab: some View { Capsule().fill(.black.opacity(0.55)).frame(width: 2, height: 16) }
}

/// The pictures; only drawn again when there are new ones.
private struct Film: View {
    @ObservedObject var tiles: Tiles
    let clip: Int, cover: CGImage?, stamp: Int
    var body: some View {
        Canvas { c, s in
            let w = s.height * 16 / 9
            let n = max(1, Int((s.width / w).rounded(.up)))
            for i in 0..<n {
                let r = CGRect(x: Double(i) * w, y: 0, width: w, height: s.height)
                if let im = tiles.near(clip, r.midX / s.width) ?? cover {
                    c.draw(Image(decorative: im, scale: 1), in: r)
                }
            }
        }.background(Ink.raised).accessibilityHidden(true)
    }
}

/// Key moments, and what the film already shows of this clip.
private struct Marks: View {
    @ObservedObject var b: BoardModel
    let scale: Double, height: Double
    var body: some View {
        let c = b.cut.clip
        let used = b.board.slots.enumerated().filter { $0.element.take.clip == c && $0.element.id != b.cut.slot }
        ZStack(alignment: .topLeading) {
            ForEach(used, id: \.element.id) { i, x in
                Rectangle().fill(.white.opacity(0.22)).overlay(alignment: .bottomLeading) {
                    Text("Shot \(i + 1)").font(.system(size: 9.5, weight: .semibold)).fixedSize().padding(3).shadow(
                        color: .black, radius: 2)
                }
                .frame(width: max(2, x.take.len * scale), height: height).clipped().overlay {
                    Rectangle().strokeBorder(.white.opacity(0.75), lineWidth: 1)
                }.offset(x: x.take.a * scale)
            }
            ForEach(Array(b.board.info[c].moments.enumerated()), id: \.offset) { _, m in
                Circle().fill(.white).frame(width: 5, height: 5).shadow(color: .black.opacity(0.8), radius: 1.5).offset(
                    x: m.t * scale - 2.5, y: 5)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Where the picture on screen is in the clip.
private struct Head: View {
    @ObservedObject var b: BoardModel
    @ObservedObject var film: Preview
    @ObservedObject var viewer: Preview
    let scale: Double
    var body: some View {
        Color.white.frame(width: 2, height: 48).shadow(color: .black.opacity(0.7), radius: 1.5).offset(
            x: b.now * scale - 1
        ).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The whole clip on one line, with the part that is on the strip. Click or drag to go to another part.
private struct Overview: View {
    @ObservedObject var b: BoardModel
    let long: Double, left: Double, part: Double, go: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let p = b.cut
            ZStack(alignment: .leading) {
                Capsule().fill(Ink.raised)
                if part < 0.999 {
                    Capsule().fill(.white.opacity(0.2)).frame(width: max(8, w * min(1, part))).offset(x: w * left)
                }
                ForEach(b.board.slots.filter { $0.take.clip == p.clip && $0.id != p.slot }) { x in
                    Color.white.opacity(0.6).frame(width: max(2, w * x.take.len / long), height: 3).offset(
                        x: w * x.take.a / long)
                }
                Capsule().fill(Ink.hot).frame(width: max(3, w * (p.b - p.a) / long)).offset(x: w * p.a / long)
            }.contentShape(.rect.inset(by: -4)).gesture(
                DragGesture(minimumDistance: 0).onChanged { go($0.location.x / w) })
        }.accessibilityHidden(true)
    }
}
