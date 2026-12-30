import AVFoundation
import SwiftUI

// MARK: Screen

struct BoardView: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var b: BoardModel
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Storyboard").font(.system(size: 24, weight: .bold).width(.expanded))
                        Text(
                            "\(b.board.slots.count) shots, \(timecode(b.board.cuts.last ?? 0))\(b.pinned > 0 ? ", \(b.pinned) pinned" : "")"
                        ).foregroundStyle(Ink.dim).font(.system(size: 13)).monospacedDigit()
                        if !b.board.skipped.isEmpty {
                            Text(
                                b.board.skipped.count == 1
                                    ? "1 clip left out" : "\(b.board.skipped.count) clips left out"
                            ).font(.system(size: 13)).foregroundStyle(Ink.dim)
                            Button("Allow Again") { b.unskip() }.buttonStyle(.plain).font(
                                .system(size: 13, weight: .medium)
                            ).foregroundStyle(Ink.hot)
                        }
                        if m.kept == .yes {
                            Label("Saved", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(Ink.dim)
                                .help("Every change is saved. You can quit and go on another day.")
                        }
                        Spacer()
                        Button {
                            b.undo()
                        } label: {
                            Label("Undo", systemImage: "arrow.uturn.backward")
                        }.buttonStyle(QuietButton()).help("Undo (Command-Z)").disabled(!b.undoable || b.busy).opacity(
                            b.undoable ? 1 : 0.4)
                        Button {
                            b.another()
                        } label: {
                            Label("Try Another Version", systemImage: "shuffle")
                        }.buttonStyle(QuietButton()).disabled(b.busy || b.pinned == b.board.slots.count)
                            .help("Keeps the shots you pinned and picks new ones for the rest")
                    }
                    HStack(alignment: .top, spacing: 24) {
                        Monitor(b: b, preview: b.preview, viewer: b.viewer)
                        SidePanel(b: b).frame(width: 330)
                    }
                    Trimmer(b: b)
                    Cards(b: b, width: g.size.width - 56, roomy: g.size.height > 690)
                }.padding(EdgeInsets(top: 44, leading: 28, bottom: 16, trailing: 28))
            }.zIndex(1)  // a card being dragged stays on top
            HStack(spacing: 16) {
                Button("Back") { withAnimation { m.screen = .setup } }.buttonStyle(QuietButton())
                if let e = m.error ?? b.trouble ?? m.unsafe {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Ink.hot).lineLimit(2)
                } else if let r = b.board.repeats {
                    Label(
                        b.board.slots[r.0].exact || b.board.slots[r.1].exact
                            ? "Shots \(r.0 + 1) and \(r.1 + 1) show some of the same footage."
                            : "There isn't enough footage left, so some moments show twice. Remove a few shots or allow a clip again.",
                        systemImage: "exclamationmark.triangle.fill"
                    ).foregroundStyle(Ink.hot).lineLimit(2)
                } else if let n = b.note {
                    Label(n, systemImage: "film.stack").foregroundStyle(Ink.text).lineLimit(2)
                } else if let n = b.news {
                    Label(n, systemImage: "music.note").foregroundStyle(Ink.text).lineLimit(2).transition(.opacity)
                } else if b.side == .clips {
                    Text(
                        b.cut.slot == nil
                            ? "Drag the orange handles to choose the part you want, then add it or drag the clip into the film."
                            : "Drag a clip into the film, or click it to choose the part you want."
                    ).foregroundStyle(Ink.dim)
                } else {
                    Text(
                        b.board.score.reel == nil
                            ? "Click a shot to watch it, or drag it to another place."
                            : "Click a shot to watch it, or drag it to another place. The music follows."
                    ).foregroundStyle(Ink.dim)
                }
                Spacer()
                Button {
                    m.make()
                } label: {
                    Label("Make Video", systemImage: "film")
                }.buttonStyle(BigButton()).keyboardShortcut(.return, modifiers: .command).disabled(b.busy)
            }.font(.system(size: 13)).padding(.horizontal, 28).frame(height: 76).background(Ink.bg).overlay(
                alignment: .top
            ) { Ink.line.frame(height: 1) }
        }
        .background {
            Group {
                Button("Previous shot") { b.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next shot") { b.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Button("Start here") { b.mark(start: true) }.keyboardShortcut("i", modifiers: [])
                Button("End here") { b.mark(start: false) }.keyboardShortcut("o", modifiers: [])
                if b.cut.slot == nil {
                    Button("Add to film") { b.add() }.keyboardShortcut("a", modifiers: []).disabled(b.busy)
                } else {
                    Button("Move shot earlier") { b.shift(-1) }.keyboardShortcut(.leftArrow, modifiers: .option)
                    Button("Move shot later") { b.shift(1) }.keyboardShortcut(.rightArrow, modifiers: .option)
                    Button("Swap") { b.swap() }.keyboardShortcut("s", modifiers: []).disabled(
                        b.busy || (!b.rolling && b.options.isEmpty))
                    Button("Pin") { b.pin() }.keyboardShortcut("p", modifiers: [])
                    Button("Remove") { b.remove() }.keyboardShortcut("\u{7F}", modifiers: []).disabled(
                        b.busy || !b.board.canRemove)
                    if b.board.hasDrop {
                        Button("Drop here") { b.land() }.keyboardShortcut("d", modifiers: []).disabled(
                            b.busy || b.rolling)
                    }
                }
                if b.carry.take != nil {
                    Button("Cancel") { b.carry.cancel() }.keyboardShortcut(.cancelAction)
                } else if b.watching {
                    Button("Back to film") { b.back() }.keyboardShortcut(.cancelAction)
                }
            }.disabled(b.typing).opacity(0).accessibilityHidden(true)
        }
        .overlay { Ghost(b: b, carry: b.carry) }.coordinateSpace(.named("board"))
        .onDisappear {
            b.preview.pause()
            b.viewer.pause()
        }
    }
}

/// The picture area, playing the film from the original clips, or one whole clip while it is being cut.
private struct Monitor: View {
    @ObservedObject var b: BoardModel
    @ObservedObject var preview: Preview
    @ObservedObject var viewer: Preview
    var body: some View {
        let on = b.watching
        let p = on ? viewer : preview
        let still = on ? b.covers[b.cut.clip] : b.face(b.slot)
        let long = on ? b.board.info[b.cut.clip].clip.duration : b.board.cuts.last ?? 0
        Color.black
            .overlay { Pic(cg: still).blur(radius: 50).opacity(0.35) }
            .overlay {
                if !b.tall { Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { Pic(cg: still) }.clipped() }
            }
            .overlay { Surface(player: preview.player).opacity(on ? 0 : 1) }
            .overlay { Surface(player: viewer.player).opacity(on && b.open ? 1 : 0) }
            .contentShape(.rect).onTapGesture { b.toggle() }
            .overlay(alignment: .bottom) {
                HStack(spacing: 12) {
                    Button {
                        b.toggle()
                    } label: {
                        Image(systemName: p.playing ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.black).frame(width: 38, height: 38).background(.white, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain).keyboardShortcut(.space, modifiers: []).disabled(b.typing).help(
                        on ? "Play the clip from here" : "Play the film from here"
                    ).accessibilityLabel(
                        p.playing ? "Pause" : on ? "Play the clip from here" : "Play the film from here")
                    Text("\(timecode(p.time)) / \(timecode(long))").font(.system(size: 13, weight: .semibold))
                        .monospacedDigit().shadow(color: .black.opacity(0.7), radius: 3)
                    Spacer()
                    if b.s.landscape && b.s.vertical {
                        Picker("Format", selection: $b.tall) {
                            Text("Landscape").tag(false)
                            Text("Vertical").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 176)
                    }
                }.padding(14).background(
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topLeading) {
                if on {
                    HStack(spacing: 8) {
                        Text(b.board.info[b.cut.clip].clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button {
                            b.back()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(
                                width: 18, height: 18
                            ).background(.white.opacity(0.18), in: .circle).contentShape(.circle)
                        }.buttonStyle(.plain).help("Back to the film (Escape)").accessibilityLabel("Back to the film")
                    }.font(.system(size: 12, weight: .semibold)).padding(.leading, 10).padding(.trailing, 5).frame(
                        height: 28
                    ).background(.black.opacity(0.6), in: .capsule).padding(12)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
    }
}

/// A bare video surface; the controls are drawn by the app.
struct Surface: NSViewRepresentable {
    let player: AVPlayer
    final class Screen: NSView {
        let film = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            film.videoGravity = .resizeAspect
            layer?.addSublayer(film)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            film.frame = bounds
            CATransaction.commit()
        }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Screen {
        let v = Screen()
        v.film.player = player
        return v
    }
    func updateNSView(_ v: Screen, context: Context) { if v.film.player !== player { v.film.player = player } }
}

/// The selected shot, or all clips.
private struct SidePanel: View {
    @ObservedObject var b: BoardModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Show", selection: $b.side) {
                Text("Shot").tag(BoardModel.Side.shot)
                Text("All Clips (\(b.board.info.count))").tag(BoardModel.Side.clips)
            }.pickerStyle(.segmented).labelsHidden()
            if b.side == .shot { ShotPanel(b: b, preview: b.preview) } else { Library(b: b) }
        }.frame(maxHeight: .infinity, alignment: .top)
    }
}

/// What the selected shot is, and what can be done with it.
private struct ShotPanel: View {
    @ObservedObject var b: BoardModel
    @ObservedObject var preview: Preview
    var body: some View {
        let i = b.selected
        let slot = b.slot
        let t = slot.take
        let c = b.board.info[t.clip]
        let place = i == b.board.drop ? "The drop" : i == 0 ? "Opening" : i == b.board.slots.count - 1 ? "Ending" : nil
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Shot \(i + 1)").font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    Spacer()
                    if let place { Text(place).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.hot) }
                }
                Text(c.clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(
                    c.clip.url.lastPathComponent)
                Text(
                    "\(String(format: "%.1f", t.len / t.speed)) seconds\(Pace.words(t.speed, t.hit))\(slot.exact ? ", cut by hand" : "")"
                ).foregroundStyle(Ink.dim).monospacedDigit()
            }.font(.system(size: 13))
            HStack(spacing: 8) {
                tile("Swap", "arrow.triangle.2.circlepath", "Put the next best shot here (S)") { b.swap() }.disabled(
                    b.busy || (!b.rolling && b.options.isEmpty))
                tile(
                    slot.pinned ? "Pinned" : "Pin", slot.pinned ? "pin.fill" : "pin",
                    "Keep this shot when you try another version (P)", on: slot.pinned
                ) { b.pin() }.accessibilityAddTraits(slot.pinned ? .isSelected : [])
                tile(
                    "Remove", "minus.circle",
                    slot.exact || b.s.template == .vlog
                        ? "Take this shot out; the film gets shorter (Delete)"
                        : "Take this shot out; the one next to it runs longer (Delete)"
                ) { b.remove() }.disabled(b.busy || !b.board.canRemove)
                if b.board.hasDrop {
                    tile(
                        i == b.board.drop ? "Drop" : "Drop Here", "music.note",
                        i == b.board.drop
                            ? "The music's big moment is on this shot"
                            : "Cut the music so its big moment lands on this shot (D)", on: i == b.board.drop
                    ) { b.land() }.disabled(b.busy || b.rolling)
                }
                tile("Skip Clip", "eye.slash", "Don't use anything from this clip") { b.skip() }.disabled(
                    b.busy || !b.board.canSkip(t.clip))
            }
            Text("Use instead").font(.system(size: 14, weight: .semibold))
            if b.rolling {
                note("Pause on a shot to see what else would fit.")
            } else if b.options.isEmpty {
                note("Nothing else in your footage fits here.")
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(b.options, id: \.self) { o in
                            let n = b.board.info[o.clip].clip.url.lastPathComponent
                            Button {
                                b.use(o)
                            } label: {
                                Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { Pic(cg: b.faces[o]) }
                                    .clipShape(.rect(cornerRadius: 6)).contentShape(.rect)
                            }
                            .buttonStyle(Lift()).disabled(b.busy).help("\(n), from \(timecode(o.a))")
                            .accessibilityLabel("Use \(n) from \(timecode(o.a))")
                        }
                    }
                }.scrollIndicators(.never)
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }
    private func note(_ t: String) -> some View { Text(t).font(.system(size: 13)).foregroundStyle(Ink.dim) }
    private func tile(_ t: String, _ icon: String, _ help: String, on: Bool = false, _ f: @escaping () -> Void)
        -> some View
    {
        Button(action: f) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium)).frame(height: 20)
                Text(t).font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8).padding(
                    .horizontal, 5)
            }
        }.buttonStyle(Tile(on: on)).help(help)
    }
}

private struct Tile: ButtonStyle {
    let on: Bool
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.frame(maxWidth: .infinity).frame(height: 56).foregroundStyle(on ? Color.black.opacity(0.88) : Ink.text)
            .background((on ? Ink.hot : Ink.raised).opacity(c.isPressed ? 0.6 : 1), in: .rect(cornerRadius: 10))
            .opacity(enabled ? 1 : 0.4).contentShape(.rect)
    }
}
/// Brightens under the pointer.
private struct Lift: ButtonStyle {
    @State private var over = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(over ? 0.9 : 0), lineWidth: 2) }
            .opacity(c.isPressed ? 0.7 : 1).onHover { over = $0 }
    }
}

/// Every shot in order, to click or to drag to another place. Clips from the library can be let go in between.
private struct Cards: View {
    @ObservedObject var b: BoardModel
    let width: Double, roomy: Bool
    /// A shot on its way to another place. `at` is the pointer, `grab` how far it is from the middle of the card.
    private struct Lifted {
        let id: Int, from: Int
        var to: Int, at: CGPoint
        let grab: CGSize
    }
    private struct Cell: Identifiable {
        let id: Int
        var slot: Board.Slot?
    }
    @State private var lifted: Lifted?
    // The rest of this drag does nothing: Escape was pressed, or it began between cards.
    @State private var dropped = false
    @State private var settling = false  // let go, and gliding into its place
    @GestureState private var held = false  // goes back to false however a drag ends
    @State private var scroll = ScrollPosition(edge: .top)
    @State private var top = 0.0  // how far down it is scrolled

    var body: some View {
        // A clip being carried gets a free place, even when the last row is full.
        let carry = b.carry
        let n = b.board.slots.count
        let g = CardGrid(n + (carry.take == nil ? 0 : 1), width: width, roomy: roomy)
        let w = g.w
        let h = g.h
        let height = g.height
        let big = b.board.drop.map { b.board.slots[$0].id }
        /// Far above or below the cards means leaving the shot where it was.
        func aim() {
            guard let l = lifted, !settling else { return }
            let to = l.at.y < -h || l.at.y > height + h ? l.from : g.place(l.at, top)
            if to != l.to { withAnimation(.snappy(duration: 0.22)) { lifted?.to = to } }
        }
        return ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(w), spacing: CardGrid.gap), count: g.cols),
                alignment: .leading, spacing: CardGrid.gap
            ) {
                ForEach(Array(order(carry.gap).enumerated()), id: \.element.id) { i, cell in
                    if let slot = cell.slot, slot.id != lifted?.id {
                        Button {
                            b.select(i)
                        } label: {
                            Card(
                                b: b, i: i, slot: slot, big: slot.id == big,
                                on: b.board.slots[b.selected].id == slot.id, still: lifted != nil || carry.take != nil)
                        }
                        .buttonStyle(.plain).frame(width: w, height: h).help("Click to watch, drag to move")
                        .accessibilityLabel(
                            "Shot \(i + 1), \(secs(slot)) seconds\(slot.pinned ? ", pinned" : "")\(slot.id == big ? ", the drop" : "")"
                        ).accessibilityAddTraits(b.selected == i ? .isSelected : [])
                        .accessibilityAction(named: "Move Earlier") { b.move(i, to: i - 1) }.accessibilityAction(
                            named: "Move Later"
                        ) { b.move(i, to: i + 1) }
                    } else {
                        RoundedRectangle(cornerRadius: 8).fill(Ink.hot.opacity(0.12)).strokeBorder(
                            Ink.hot.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                        ).frame(width: w, height: h)
                    }
                }
            }
        }
        .scrollIndicators(.never).scrollPosition($scroll).onScrollGeometryChange(for: Double.self) {
            $0.contentOffset.y
        } action: {
            top = $1
            carry.top = $1
            aim()
            carry.aim()
        }
        .frame(height: height).coordinateSpace(.named("cards"))
        .onChange(of: g, initial: true) { carry.grid = g }
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named("board"))
        } action: {
            carry.box = $0
            carry.aim()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("cards"))
                .updating($held) { _, h, _ in h = true }
                .onChanged { d in
                    if dropped { return }
                    if settling {
                        dropped = true
                        return
                    }
                    if lifted == nil {
                        guard !b.busy else {
                            dropped = true
                            return
                        }
                        let i = g.place(d.startLocation, top)
                        let mid = g.middle(i, top)
                        guard abs(d.startLocation.x - mid.x) < w / 2, abs(d.startLocation.y - mid.y) < h / 2 else {
                            dropped = true
                            return
                        }
                        b.preview.pause()
                        b.viewer.pause()
                        lifted = Lifted(
                            id: b.board.slots[i].id, from: i, to: i, at: d.location,
                            grab: CGSize(width: d.startLocation.x - mid.x, height: d.startLocation.y - mid.y))
                    }
                    lifted?.at = d.location
                    aim()
                }
                .onEnded { _ in
                    defer { dropped = false }
                    guard !settling, let l = lifted, let i = b.board.slots.firstIndex(where: { $0.id == l.id }) else {
                        return
                    }
                    if i != l.to { b.move(i, to: l.to) } else { b.select(i, play: false) }
                    // The cards stay in their new order until the film has caught up.
                    settling = true
                    let m = g.middle(l.to, top)
                    withAnimation(.snappy(duration: 0.2)) {
                        lifted?.at = CGPoint(x: m.x + l.grab.width, y: m.y + l.grab.height)
                    }
                    Task {
                        try? await Task.sleep(for: .milliseconds(220))
                        while b.busy { try? await Task.sleep(for: .milliseconds(10)) }
                        lifted = nil
                        settling = false
                    }
                }
        )
        // The system can break a drag off, when another window takes over for example. The shot goes back then.
        .onChange(of: held) {
            if !held {
                dropped = false
                if lifted != nil, !settling { withAnimation(.snappy(duration: 0.22)) { lifted = nil } }
            }
        }
        .overlay {
            if let l = lifted, let i = order(nil).firstIndex(where: { $0.id == l.id }), let slot = order(nil)[i].slot {
                Card(b: b, i: i, slot: slot, big: l.id == big, on: true, still: true).frame(width: w, height: h)
                    .scaleEffect(1.08).shadow(color: .black.opacity(0.6), radius: 14, y: 6)
                    .position(x: l.at.x - l.grab.width, y: l.at.y - l.grab.height).allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background {
            if lifted != nil, !settling {
                Button("Cancel") {
                    withAnimation(.snappy(duration: 0.22)) { lifted = nil }
                    dropped = true
                }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
            }
        }
        // Held near the edge, longer films scroll on.
        .task(id: lifted != nil || carry.take != nil) {
            while lifted != nil || carry.take != nil, !Task.isCancelled {
                let y =
                    settling || carry.landing
                    ? nil : lifted?.at.y ?? (carry.gap == nil ? nil : carry.at.y - carry.box.minY)
                let most = carry.grid?.most ?? 0
                if let y, most > 0 {
                    let v = y < h * 0.35 ? -7.0 : y > height - h * 0.35 ? 7 : 0
                    let to = clamp(top + v, 0, most)
                    if v != 0, to != top { scroll.scrollTo(y: to) }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        .onChange(of: Spot(i: b.selected, n: n)) {
            let y = Double(b.selected / g.cols) * (h + CardGrid.gap)
            if y < top {
                withAnimation { scroll.scrollTo(y: y) }
            } else if y + h > top + height {
                withAnimation { scroll.scrollTo(y: y + h - height) }
            }
        }
        .zIndex(1)
    }
    private struct Spot: Equatable { let i: Int, n: Int }
    /// The shots as they would be if the one being dragged were let go now, with room for a clip from the library.
    private func order(_ gap: Int?) -> [Cell] {
        var s = b.board.slots.map { Cell(id: $0.id, slot: $0) }
        if let l = lifted, let i = s.firstIndex(where: { $0.id == l.id }) {
            s.insert(s.remove(at: i), at: min(l.to, s.count - 1))
        }
        if let gap { s.insert(Cell(id: -1), at: min(gap, s.count)) }
        return s
    }
    private func secs(_ s: Board.Slot) -> String { String(format: "%.1f", s.take.len / s.take.speed) }
}

private struct Card: View {
    @ObservedObject var b: BoardModel
    let i: Int, slot: Board.Slot, big: Bool, on: Bool, still: Bool
    var body: some View {
        Color.clear.overlay { Pic(cg: b.face(slot)).id(slot.home).transition(.opacity) }
            .overlay(alignment: .bottom) {
                HStack {
                    Chip("\(i + 1)")
                    Spacer(minLength: 0)
                    if slot.take.hit != nil {
                        Chip(Pace.bent)
                    } else if slot.take.speed != 1 {
                        Chip(Pace.sign(slot.take.speed))
                    }
                    Chip(String(format: "%.1f s", slot.take.len / slot.take.speed))
                }.padding(5)
            }
            .overlay(alignment: .topLeading) {
                if big {
                    Text("Drop").font(.system(size: 10, weight: .bold)).foregroundStyle(.black.opacity(0.88)).padding(
                        .horizontal, 5
                    ).padding(.vertical, 1.5).background(Ink.hot, in: .rect(cornerRadius: 4)).padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if slot.pinned {
                    Image(systemName: "pin.fill").font(.system(size: 9.5, weight: .bold)).foregroundStyle(
                        .black.opacity(0.88)
                    ).frame(width: 19, height: 19).background(Ink.hot, in: .circle).padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !still, b.board.cuts.indices.contains(i + 1) {
                    Playhead(preview: b.preview, from: b.board.cuts[i], to: b.board.cuts[i + 1])
                }
            }
            .clipShape(.rect(cornerRadius: 8)).overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Ink.hot : .clear, lineWidth: 2.5)
            }.contentShape(.rect)
    }
}

private struct Playhead: View {
    @ObservedObject var preview: Preview
    let from: Double, to: Double
    var body: some View {
        GeometryReader { g in
            if preview.playing, preview.time >= from, preview.time < to {
                Ink.hot.frame(width: g.size.width * (preview.time - from) / (to - from), height: 3).frame(
                    maxHeight: .infinity, alignment: .bottom)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
