import AVKit
import SwiftUI

/// Testing aid: `--snap <folder>` saves a picture of each screen; with `--auto` it also presses Start and tries the storyboard.
@MainActor enum Snap {
    static var dir = URL(fileURLWithPath: "/")
    static var view: NSView? { NSApp.windows.first { $0.isVisible && $0.contentView != nil }?.contentView?.superview }
    static func save(_ name: String) {
        guard let v = view, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
    }
    static func pictures(_ b: BoardModel, _ when: String) async {
        func missing() -> [Take] { (b.board.slots.map(\.take) + b.options).filter { b.faces[$0] == nil } }
        // Drawing takes longer while other tests run.
        for _ in 0..<120 where !missing().isEmpty { await rest(0.05) }
        let blank = missing()
        print(
            blank.isEmpty ? "ok    " : "WRONG ", "every picture is drawn \(when)",
            blank.map {
                "\(b.board.info[$0.clip].clip.url.lastPathComponent) at \(b.board.instant($0)) of \(b.board.info[$0.clip].clip.duration)"
            })
    }
    static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    /// Presses a key the way a person would.
    static func key(_ c: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
        guard let w = view?.window,
            let e = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                isARepeat: false, keyCode: code)
        else { return }
        NSApp.sendEvent(e)
    }
    // The cards on screen, found the way they are laid out.
    static var scrolls: [NSScrollView] {
        func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(all) }
        return view.map { all($0) } ?? []
    }
    static var strip: NSScrollView? { scrolls.max { $0.bounds.width < $1.bounds.width } }
    static var bar: NSScrollView? { scrolls.first { abs($0.bounds.height - 48) < 1 } }
    static var shelf: NSScrollView? { scrolls.first { abs($0.bounds.width - 330) < 2 } }
    /// A moment of the clip on the cutting bar, in the window.
    static func spot(_ t: Double, _ long: Double) -> NSPoint {
        guard let s = bar, let d = s.documentView else { return .zero }
        let box = s.convert(s.bounds, to: nil)
        return NSPoint(x: box.minX + t / long * d.bounds.width - s.contentView.bounds.minX, y: box.midY)
    }
    /// The middle of a clip in the library.
    static func book(_ i: Int) -> NSPoint {
        guard let s = shelf, let d = s.documentView else { return .zero }
        let box = s.convert(s.bounds, to: nil)
        let w = (box.width - 10) / 2
        let rows = Double((Snap.books + 1) / 2)
        let h = (d.bounds.height + 12) / rows
        return NSPoint(
            x: box.minX + (i % 2 == 0 ? w / 2 : w * 1.5 + 10),
            y: box.maxY - (Double(i / 2) * h + w * 9 / 32) + s.contentView.bounds.minY)
    }
    static var books = 0
    /// The middle of a card in the window.
    static func card(_ i: Int) -> NSPoint {
        guard let s = strip else { return .zero }
        let W = s.bounds.width
        let cols = max(1, Int((W + 8) / 126))
        let w = (W - 8 * Double(cols - 1)) / Double(cols)
        let h = w * 9 / 16
        let box = s.convert(s.bounds, to: nil)
        return NSPoint(
            x: box.minX + (Double(i % cols) + 0.5) * (w + 8) - 4,
            y: box.maxY - ((Double(i / cols) + 0.5) * (h + 8) - 4) + s.contentView.bounds.minY)
    }
    /// Real clicks and moves by whoever sits at this Mac would mix with the test's own.
    static var own = false, others = 0
    /// Test windows stay behind the others, but have to take the mouse as if they were in front.
    static func pretend() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        let imp = imp_implementationWithBlock(yes)
        if let w = view?.window {
            for n in ["isKeyWindow", "isMainWindow"] {
                class_replaceMethod(Swift.type(of: w), NSSelectorFromString(n), imp, "B@:")
            }
        }
        class_replaceMethod(Swift.type(of: NSApp), NSSelectorFromString("isActive"), imp, "B@:")
        if let w = view?.window {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w)
        }
    }
    static func alone() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
            if own { return e }
            others += 1
            return nil
        }
    }
    static func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
        own = true
        defer { own = false }
        guard let w = view?.window,
            let e = NSEvent.mouseEvent(
                with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return }
        NSApp.sendEvent(e)
    }
    static var steps: [(work: Double, time: Double)] = []
    /// Presses the mouse, moves it along and lets go, the way a person would.
    static func drag(
        _ from: NSPoint, _ place: @autoclosure () -> NSPoint, hold: Double = 0.15, photo: String? = nil,
        before: () async -> Void = {}
    ) async {
        func work() -> Double {
            var u = rusage()
            getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        mouse(.leftMouseDown, from)
        await rest(0.05)
        let w0 = work()
        let t0 = Date()
        defer { steps.append((work() - w0, Date().timeIntervalSince(t0))) }
        // Things may make room once the drag has begun, so look again where it should go.
        let first = place()
        for k in 1...14 {
            let f = Double(k) / 14
            let to = k < 5 ? first : place()
            mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f))
            await rest(0.02)
        }
        await rest(hold)
        let to = place()
        mouse(.leftMouseDragged, to)
        await rest(0.05)
        if let photo { save(photo) }
        await before()
        mouse(.leftMouseUp, to)
        await rest(0.05)
    }
    /// Moves shots by dragging them and checks that film and music follow.
    static func arrange(_ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func ids() -> [Int] { b.board.slots.map(\.id) }
        func moved(_ l: [Int], _ i: Int, _ j: Int) -> [Int] {
            var l = l
            l.insert(l.remove(at: i), at: j)
            return l
        }
        // Hidden windows are slowed down by the system, so wait for the change itself, up to six seconds.
        func settled(change: Bool = true) async {
            let was = ids()
            let drop = b.board.drop
            if change {
                for _ in 0..<120 where ids() == was && b.board.drop == drop { await rest(0.05) }
            } else {
                await rest(1)
            }
            while b.busy { await rest(0.02) }
            await rest(0.5)
        }
        b.preview.pause()
        b.select(0, play: false)
        await rest(0.5)
        guard strip != nil else { return say(false, "the cards can be found") }
        alone()
        defer { print("      ", others, "mouse events from outside the test held back") }
        let start = b.board
        let n = start.slots.count
        let big = start.drop.map { start.slots[$0].id }
        mouse(.leftMouseDown, card(1))
        await rest(0.05)
        mouse(.leftMouseUp, card(1))
        await rest(0.7)
        say(b.selected == 1 && b.preview.playing, "a click still plays a shot")
        b.preview.pause()
        await drag(card(1), card(3), photo: "arrange-drag")
        await settled()
        say(ids() == moved(start.slots.map(\.id), 1, 3), "dragging shot 2 to place 4 moves it")
        say(b.selected == 3, "it stays selected")
        say(b.news != nil || b.board.score.reel == nil, b.news ?? "no music to tell about")
        save("arrange-moved")
        key("z", 6, .command)
        await rest(0.8)
        say(
            b.board.slots == start.slots && b.board.cuts == start.cuts && b.board.score.parts == start.score.parts,
            "Command-Z brings order, cuts and music back")
        await drag(card(2), NSPoint(x: card(2).x + 60, y: card(2).y + 330))
        await settled(change: false)
        say(ids() == start.slots.map(\.id), "let go far away, nothing moves")
        await drag(card(2), card(0)) {
            key("\u{1B}", 53)
            await rest(0.3)
        }
        await settled(change: false)
        say(ids() == start.slots.map(\.id), "Escape puts the shot back")
        b.select(1, play: false)
        await rest(0.3)
        key("\u{F703}", 124, .option)
        await settled()
        say(ids() == moved(start.slots.map(\.id), 1, 2) && b.selected == 2, "Option-right arrow moves a shot later")
        b.undo()
        await rest(0.6)
        if let big, let d = start.drop {
            b.select(d + 1, play: false)
            await rest(0.8)  // scrolls it into view
            await drag(card(d + 1), card(max(0, d - 2)))
            await settled()
            say(
                b.board.drop.map { b.board.slots[$0].id } == big && b.board.drop == d + 1
                    && b.board.score.parts != start.score.parts,
                "a shot dragged in front of the drop: the music is cut again, the drop stays on its shot")
            say(
                abs(b.board.cuts[d + 1] - b.board.score.drop) < 0.02,
                String(format: "the drop moved from %.1f s to %.1f s", start.cuts[d], b.board.cuts[d + 1]))
            save("arrange-drop")
            b.select(1, play: false)
            await rest(0.4)
            key("d", 2)
            await settled()
            say(
                b.board.drop == 1 && abs(b.board.cuts[1] - b.board.score.drop) < 0.02, "D puts the drop on another shot"
            )
            save("arrange-land")
            b.undo()
            await rest(0.4)
            b.undo()
            await rest(0.8)
            say(
                b.board.slots == start.slots && b.board.score.parts == start.score.parts && b.board.drop == start.drop,
                "undone twice, it is the first film again")
        }
        if let s = strip, let doc = s.documentView, doc.bounds.height > s.bounds.height + 20 {
            // Hold the first shot at the lower edge until the cards have scrolled to the end.
            b.select(0, play: false)
            await rest(0.6)  // it may be scrolled away
            let low = NSPoint(x: card(0).x, y: s.convert(s.bounds, to: nil).minY + 6)
            await drag(card(0), low, hold: 2.5, photo: "arrange-scroll")
            await settled()
            let at = ids().firstIndex(of: start.slots[0].id) ?? 0
            say(at > n / 2, "held at the lower edge, the cards scroll and the shot lands at place \(at + 1) of \(n)")
            b.undo()
            await rest(0.6)
        }
        await drag(card(0), card(2))
        await settled()
        b.preview.pause()
        await rest(0.3)
        let t = b.preview.time
        b.toggle()
        await rest(2)
        say(b.rolling && b.preview.time > t + 1 && b.trouble == nil, b.trouble ?? "the new order plays")
        b.preview.pause()
        await rest(1)
        await pictures(b, "after moving")
        print(
            "       drags of 14 steps, processor and clock seconds:",
            steps.map { String(format: "%.2f/%.2f", $0.work, $0.time) }, "window visible:",
            view?.window?.occlusionState.contains(.visible) ?? false)
    }
    static func tap(_ p: NSPoint) async {
        mouse(.leftMouseDown, p)
        await rest(0.05)
        mouse(.leftMouseUp, p)
        await rest(0.05)
    }
    static func type(_ t: String) async {
        for c in t {
            key(String(c), c == "\r" ? 36 : 0)
            await rest(0.03)
        }
    }
    /// Watches, cuts and adds clips from the library with the mouse and the keyboard.
    static func cutting(_ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func until(_ s: Double = 6, _ f: () -> Bool) async {
            for _ in 0..<Int(s / 0.05) where !f() { await rest(0.05) }
        }
        func near(_ x: Double, _ y: Double, _ by: Double = 0.06) -> Bool { abs(x - y) < by }
        func same(_ x: Board, _ y: Board) -> Bool {
            x.slots == y.slots && x.cuts == y.cuts && x.drop == y.drop && x.score.parts == y.score.parts
        }
        // As after a long session, when older pictures are cleared all the time.
        b.room = 1
        defer { b.room = 150 }
        steps = []
        alone()
        b.preview.pause()
        b.select(0, play: false)
        await rest(0.6)
        let start = b.board
        let n = start.slots.count
        let long = start.cuts[n]
        books = b.board.info.count
        b.side = .clips
        await rest(1)
        say(b.covers.count == books, "\(books) clips in the library, each with a picture")
        save("library")
        guard shelf != nil, bar != nil else { return say(false, "library and cutting bar can be found") }
        // A clip that is long enough to cut.
        let c = min(2, books - 1)
        let dur = b.board.info[c].clip.duration
        await tap(book(c))
        await until { b.open && b.viewer.playing }
        say(
            b.watching && b.cut.clip == c && b.cut.slot == nil && b.viewer.playing,
            "a click opens clip \(c + 1) and plays the suggested part, \(clock(b.cut.a)) to \(clock(b.cut.b))")
        say(near(b.viewer.time, b.cut.a, 0.5), "from its start")
        let len0 = b.cut.b - b.cut.a
        await rest(len0 + 0.6)
        say(
            !b.viewer.playing && near(b.viewer.time, b.cut.b, 0.12),
            String(format: "and stops at its end (%.2f)", b.viewer.time))
        save("library-clip")
        say(
            b.tiles.pics[c]?.allSatisfy { $0 != nil } == true, "the strip shows \(b.tiles.pics[c]?.count ?? 0) pictures"
        )
        // The handles.
        var p = b.cut
        let k = (bar?.documentView?.bounds.width ?? 1) / dur
        await drag(spot(p.b, dur) + NSPoint(x: 5, y: 0), spot(p.b, dur) + NSPoint(x: 45, y: 0), photo: "cut-to")
        await rest(0.3)
        say(
            b.cut.a == p.a && near(b.cut.b, min(dur, p.b + 40 / k)),
            "dragging the right handle ends it at \(clock(b.cut.b))")
        say(near(b.viewer.time, b.cut.b, 0.1), "and the picture follows")
        p = b.cut
        await drag(spot(p.a, dur) - NSPoint(x: 5, y: 0), spot(p.a, dur) + NSPoint(x: 15, y: 0))
        await rest(0.3)
        say(b.cut.b == p.b && near(b.cut.a, p.a + 20 / k), "dragging the left handle starts it at \(clock(b.cut.a))")
        p = b.cut
        let way = p.b + 1.2 < dur ? 30.0 : -30.0
        await drag(spot((p.a + p.b) / 2, dur), spot((p.a + p.b) / 2, dur) + NSPoint(x: way, y: 0))
        await rest(0.3)
        say(
            near(b.cut.a, p.a + way / k) && near(b.cut.b - b.cut.a, p.b - p.a, 0.001),
            "dragging the middle shows another part of the same length")
        p = b.cut
        await tap(spot(max(0.2, p.a - 0.6), dur))
        await rest(0.4)
        say(b.cut == p && near(b.viewer.time, max(0.2, p.a - 0.6)), "a click beside it only looks there")
        // Typing a time.
        let from = bar!.convert(bar!.bounds, to: nil)
        let box = NSPoint(x: from.minX - 14 - 52, y: from.midY + 4)
        await tap(box)
        await rest(0.4)
        say(b.typing, "a click on From lets you type")
        view?.window?.fieldEditor(false, for: nil)?.selectAll(nil)
        await type("0:02.5")
        await rest(0.1)
        save("cut-typing")
        await type("\r")
        await rest(0.6)
        say(
            !b.typing && near(b.cut.a, 2.5, 0.001) && b.board.slots == start.slots,
            "typing 0:02.5 starts it at \(clock(b.cut.a)), and the letters aren't taken for commands")
        // Into the film.
        b.set(to: b.cut.a + 2.4)
        await rest(0.4)
        p = b.cut
        let want = b.board.piece(p.clip, p.a, p.b)
        await drag(book(c), card(2), photo: "library-drag")
        await until { b.board.slots.count == n + 1 }
        await rest(0.6)
        let x = b.board.slots[2]
        say(
            b.board.slots.count == n + 1 && x.take.clip == c && x.take.a == want.a && near(x.take.len, want.len, 0.001),
            "dragged between shots 2 and 3, it is there from \(clock(x.take.a)) to \(clock(x.take.a + x.take.len))")
        say(
            b.selected == 2 && x.pinned && b.board.slots.filter { $0.id != x.id }.map(\.id) == start.slots.map(\.id),
            "selected and pinned, the others in their order")
        say(
            near(b.board.cuts[n + 1], long + 2.4, 0.02),
            String(format: "the film is %.1f s instead of %.1f s", b.board.cuts[n + 1], long))
        say(b.news != nil, b.news ?? "no message")
        say(
            b.carry.take == nil && !b.watching && b.cut.slot == x.id,
            "back to the film, the new shot on the cutting bar")
        save("library-added")
        await rest(1)
        await pictures(b, "after adding")
        let added = b.board
        await tap(book(c))
        await until { b.open }
        await rest(0.3)
        say(
            !b.cut.slotted && !want.overlaps(b.board.piece(c, b.cut.a, b.cut.b)),
            "the clip now suggests another part, \(clock(b.cut.a)) to \(clock(b.cut.b))")
        key("a", 0)
        await until { b.board.slots.count == n + 2 }
        await rest(0.6)
        say(
            b.board.slots.count == n + 2 && b.selected == 3 && b.board.slots[3].take.clip == c,
            "A adds it after the selected shot")
        key("z", 6, .command)
        await rest(0.8)
        say(same(b.board, added), "Command-Z takes it out")
        key("z", 6, .command)
        await rest(0.8)
        say(same(b.board, start), "and once more brings the first film back")
        // Drags that change nothing.
        await drag(book(c), NSPoint(x: card(1).x, y: card(1).y + 260))
        await rest(1)
        say(same(b.board, start) && b.carry.take == nil, "let go away from the film, nothing is added")
        await drag(book(0), card(1)) {
            key("\u{1B}", 53)
            await rest(0.3)
        }
        await rest(1)
        say(same(b.board, start) && b.carry.take == nil, "Escape cancels it")
        say(b.board.slots.allSatisfy { b.faces[$0.take] != nil }, "and no shot lost its picture")
        await drag(book(0), card(n))
        await until { b.board.slots.count == n + 1 }
        await rest(0.4)
        if !(strip!.documentView!.bounds.height > strip!.bounds.height + 20) {
            say(b.board.slots.last?.take.clip == 0, "let go after the last shot, it becomes the ending")
        }
        if !same(b.board, start) {
            b.undo()
            await rest(0.8)
        }
        // Cutting a shot of the film.
        b.side = .shot
        b.select(1, play: false)
        await rest(0.6)
        let h = b.slot.take
        let all = b.board.info[h.clip].clip.duration
        await drag(
            spot(h.a + h.len, all) + NSPoint(x: 5, y: 0), spot(h.a + h.len, all) - NSPoint(x: 15, y: 0),
            photo: "cut-shot")
        await until { b.board.slots[1].exact }
        await rest(0.6)
        let y = b.board.slots[1]
        say(
            y.exact && y.take.a == h.a && y.take.len < h.len && y.pinned,
            String(format: "a shot of the film cut from %.2f s to %.2f s", h.len / h.speed, y.take.len / y.take.speed))
        say(
            near(b.board.cuts[n], long - start.slots[1].want + y.want, 0.02) && !b.watching,
            String(format: "the film is %.2f s instead of %.2f s, and back on screen", b.board.cuts[n], long))
        say(b.news != nil, b.news ?? "no message")
        save("cut-shot-done")
        key("z", 6, .command)
        await rest(0.8)
        say(same(b.board, start), "Command-Z brings it back")
        b.nudge(to: -0.1)
        b.nudge(to: -0.1)
        b.nudge(to: -0.1)
        await until { b.board.slots[1].exact }
        await rest(0.5)
        say(
            near(b.board.slots[1].take.a + b.board.slots[1].take.len, h.a + h.len - 0.3, 0.04),
            "three steps back are one cut of 0.3 s")
        b.undo()
        await rest(0.6)
        say(same(b.board, start), "undone in one step")
        // Typing that isn't finished must not cut another shot.
        let other = b.board.slots[2].take
        await tap(box)
        await rest(0.4)
        let was = b.typing
        view?.window?.fieldEditor(false, for: nil)?.selectAll(nil)
        await type("0:01.3")
        await tap(card(2))
        await rest(0.6)
        let left = b.typing
        await type("\r")
        await rest(0.6)
        say(
            was && !left && b.selected == 2 && b.board.slots[2].take == other && same(b.board, start),
            "a click on another shot drops a half-typed time")
        b.preview.pause()
        b.select(1, play: false)
        await rest(0.6)
        // Marking while it plays.
        await tap(spot(max(0.1, h.a - 0.8), all))
        await rest(0.4)
        say(b.watching && b.cut.slot == b.slot.id, "a click on the strip shows the whole clip")
        key(" ", 49)
        await rest(1)
        key("i", 34)
        let i0 = b.cut.a
        await rest(1.6)
        key("o", 31)
        let o0 = b.cut.b
        await until { b.board.slots[1].exact }
        await rest(1)
        let pace = b.board.slots[1].take.speed
        say(
            o0 - i0 > 1.2 * pace && o0 - i0 < 2.2 * pace && near(b.board.slots[1].take.a, i0, 0.001)
                && near(b.board.slots[1].take.a + b.board.slots[1].take.len, o0, 0.04),
            "I and O cut it while it plays, \(clock(i0)) to \(clock(o0))")
        say(b.watching, "the clip stays on screen")
        save("cut-marks")
        key("\u{1B}", 53)
        await rest(0.5)
        say(!b.watching, "Escape goes back to the film")
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        await rest(0.5)
        // Upright, and playing on.
        if b.s.vertical, b.s.landscape {
            b.browse(c, play: false)
            await until { b.open }
            b.look(at: 5)
            await rest(0.4)
            b.tall = true
            await until { b.open }
            await rest(0.8)
            say(
                b.watching && b.trouble == nil && near(b.viewer.time, 5),
                "the clip can be seen upright, at the same moment")
            save("library-tall")
            b.tall = false
            b.back()
            await rest(0.6)
        }
        b.browse(0)
        await until { b.open }
        b.add()
        await until { b.board.slots.count == n + 1 }
        await rest(1)
        b.preview.pause()
        let t = b.preview.time
        let at = b.selected
        b.toggle()
        await rest(2.5)
        say(
            b.rolling && b.preview.time > t + 1,
            (b.trouble ?? "the film plays with the new shot") + String(format: ", %.1f to %.1f s", t, b.preview.time)
                + (b.rolling ? "" : " playing \(b.preview.playing) whole \(b.preview.whole) watching \(b.watching)"))
        b.preview.pause()
        await rest(0.4)
        b.select(at, play: false)
        b.remove()
        await until { b.board.slots.count == n }
        await rest(0.5)
        say(near(b.board.cuts[n], long, 0.001), "taken out again, the film is as long as before")
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        b.side = .shot
        await rest(0.6)
        say(same(b.board, start), "everything undone, it is the first film")
        print(
            "       drags of 14 steps, processor and clock seconds:",
            steps.map { String(format: "%.2f/%.2f", $0.work, $0.time) })
    }
    private static var awake: (any NSObjectProtocol)?
    static func run(_ m: AppModel, to d: URL) {
        dir = d
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // Tests run in hidden windows, which the system would slow down.
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Testing")
        Task {
            var n = 0
            var done = 0
            var started = false
            let a = CommandLine.arguments
            if a.contains("--continue") {
                await rest(1)
                pretend()
                await goOn(m)
            }
            while true {
                await rest(2.5)
                n += 1
                if n == 1 { pretend() }
                save("\(m.screen)\(m.screen == .working ? "\(n)" : "")")
                if m.screen == .setup, !started, n > 2, a.contains("--auto") {
                    started = true
                    m.opts.length = a.contains("--long") ? 45 : 20
                    m.opts.review = !a.contains("--straight")
                    if a.contains("--small") { view?.window?.setContentSize(NSSize(width: 1080, height: 720)) }
                    if let t = a.compactMap(Template.init).first { m.opts.template = t }
                    if a.contains("--custom") { await longer(m) }
                    if a.contains("--moments") { await naming(m) }
                    m.start()
                    if a.contains("--cancel") {
                        await rest(7)
                        let at = m.stage
                        await m.stop()
                        await rest(1)
                        print("cancelled during", at, "now on", m.screen, m.error ?? "no error")
                        m.close()
                        exit(0)
                    }
                }
                if m.screen == .board, a.contains("--custom"), let b = m.board {
                    await longBoard(m, b)
                    exit(0)
                }
                if m.screen == .board, a.contains("--speeding"), let b = m.board {
                    await speeding(m, b)
                    exit(0)
                }
                if m.screen == .board, a.contains("--moments"), let b = m.board {
                    await moments(m, b)
                    exit(0)
                }
                if m.screen == .board, a.contains("--leave"), let b = m.board { await leave(m, b) }
                if m.screen == .board, a.contains("--auto"), let b = m.board {
                    await board(m, b, quick: a.contains("--arrange-only") || a.contains("--cut-only"))
                }
                if m.screen == .done {
                    func find(_ v: NSView) -> AVPlayerView? {
                        (v as? AVPlayerView) ?? v.subviews.lazy.compactMap(find).first
                    }
                    let p = view.flatMap(find)
                    done += 1
                    print(
                        "done screen, player:", p != nil, "ready:", p?.isReadyForDisplay ?? false, "seconds:",
                        p?.player?.currentItem?.duration.seconds ?? 0)
                    if done == 2 {
                        if a.contains("--tour") { await tour(m) }
                        m.close()
                        exit(0)
                    }
                }
            }
        }
    }
    /// Tries slow motion and time-lapse on shots of the film and on a clip from the library, looks at About, and makes the video.
    static func speeding(_ m: AppModel, _ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func until(_ f: () -> Bool) async { for _ in 0..<240 where !f() { await rest(0.05) } }
        await rest(1)
        m.about = true
        await rest(1.5)
        if let w = NSApp.windows.first(where: \.isSheet), let v = w.contentView?.superview,
            let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)
        {
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("about.png"))
            say(true, "About opens, \(Int(v.bounds.width)) by \(Int(v.bounds.height))")
        } else {
            say(false, "About doesn't open")
        }
        m.about = false
        await until { !NSApp.windows.contains(where: \.isSheet) }
        await rest(0.5)
        say(!NSApp.windows.contains(where: \.isSheet), "and closes")
        let start = b.board
        b.select(1, play: false)
        await rest(0.6)
        let was = b.slot.take
        let can = b.board.speeds(was.clip)
        if CommandLine.arguments.contains("--rates") {
            for wait in [true, false] {
                b.preview.player.automaticallyWaitsToMinimizeStalling = wait
                for v in [1.0, 4, 8, 16] {
                    b.set(speed: v)
                    await until { b.board.slots[1].take.speed == v && !b.busy }
                    await rest(1.5)
                    b.select(1, play: false)
                    await rest(0.6)
                    let p0 = b.preview.time
                    let q = b.preview.player
                    b.preview.toggle()
                    var told: [String] = []
                    for _ in 0..<12 {
                        await rest(0.2)
                        told.append(
                            String(format: "%.1f%@", b.preview.time - p0, q.timeControlStatus == .playing ? "" : "w"))
                    }
                    print(
                        "RATE \(v) waits \(wait):", told.joined(separator: " "),
                        q.reasonForWaitingToPlay?.rawValue ?? "-")
                    b.preview.pause()
                    await rest(0.3)
                }
            }
            exit(0)
        }
        for v in can where v != was.speed {
            let old = b.board.cuts.last!
            let len = b.slot.want
            b.set(speed: v)
            await until { b.board.slots[1].take.speed == v && !b.busy }
            await rest(0.4)
            let t = b.board.slots[1].take
            let now = t.len / v
            say(
                t.speed == v && b.cut.speed == v && b.board.slots[1].pinned
                    && abs(b.board.cuts.last! - old - now + len) < 0.02,
                String(
                    format: "%@: %.2f s of the clip in %.2f s, the film is %.2f s", Pace.sign(v), t.len, now,
                    b.board.cuts.last!))
            b.preview.pause()
            await rest(0.8)
            b.select(1, play: true)
            let q = b.board.cuts[1]
            let w0 = Date()
            await until { b.preview.time > q + 0.04 }
            let lag = Date().timeIntervalSince(w0)
            let t0 = Date()
            let p0 = b.preview.time
            await rest(min(1.2, now * 0.5))
            let ran = b.preview.time - p0
            let wall = Date().timeIntervalSince(t0)
            say(
                b.trouble == nil && ran > wall * 0.6,
                (b.trouble ?? "") + String(format: "       plays %.2f s in %.2f s, begins after %.1f s", ran, wall, lag)
            )
            b.preview.pause()
            if v == 0.25 || v == can.last { save("speed-\(v)") }
        }
        b.set(speed: was.speed)
        await until { b.board.slots[1].take.speed == was.speed && !b.busy }
        await rest(0.4)
        let back = b.board.slots[1].take
        say(
            abs(back.a - was.a) < 0.05 && abs(back.len - was.len) < 0.05,
            String(
                format: "back to %@, it is the piece it was: %.2f+%.2f and %.2f+%.2f", Pace.name(was.speed), was.a,
                was.len, back.a, back.len))
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        await rest(0.4)
        say(b.board.slots == start.slots && b.board.cuts == start.cuts, "all of it can be undone")
        // From the library.
        let c = b.board.info.indices.max { b.board.info[$0].clip.duration < b.board.info[$1].clip.duration }!
        let n = b.board.slots.count
        b.browse(c, play: true)
        await until { b.open }
        b.set(speed: 8)
        await rest(1.5)
        say(
            b.watching && b.trouble == nil && b.cut.speed == 8 && b.viewer.player.isMuted,
            "a clip from the library runs at 8×, silent")
        let p0 = b.viewer.time
        await rest(1)
        print(String(format: "       %.1f s of the clip in a second", b.viewer.time - p0))
        save("speed-library")
        if let s = bar, let d = s.documentView {
            let k = d.bounds.width / b.board.info[c].clip.duration
            let x = s.contentView.bounds
            say(
                b.cut.a * k >= x.minX - 1 && b.cut.b * k <= x.maxX + 1,
                String(
                    format: "both handles are in sight: %.0f and %.0f, showing %.0f to %.0f", b.cut.a * k, b.cut.b * k,
                    x.minX, x.maxX))
        }
        b.add()
        await until { b.board.slots.count == n + 1 }
        await rest(0.8)
        let new = b.board.slots[b.selected].take
        say(new.speed == 8 && new.clip == c, String(format: "added as a time-lapse of %.1f s", new.len / 8))
        b.browse(c, play: false)
        await until { b.open }
        say(b.cut.speed == 1 || b.cut.slot != nil, "the clip itself is back at normal speed")
        b.back()
        await rest(0.4)
        b.select(0, play: false)
        await rest(0.6)
        b.set(speed: 0.25)
        await until { b.board.slots[0].take.speed == 0.25 && !b.busy }
        await rest(0.8)
        save("speed-board")
        let want = b.board.cuts.last!
        print("       speeds in the film:", b.board.slots.map { Pace.sign($0.take.speed) }.joined(separator: " "))
        let t0 = Date()
        m.make()
        for _ in 0..<1200 where m.screen != .done {
            await rest(0.1)
            if m.screen == .board {
                say(false, m.error ?? "it stopped")
                break
            }
        }
        for u in m.output?.films ?? [] {
            let d = (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0
            say(
                abs(d - want) < 0.05,
                String(
                    format: "%@ is %.2f s, the storyboard %.2f s, made in %.0f s", u.lastPathComponent, d, want,
                    Date().timeIntervalSince(t0)))
        }
        await rest(1)
        save("speed-done")
        m.close()
    }
    /// Fills in the titles on the setup screen.
    static func naming(_ m: AppModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        guard let v = view else { return }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let bar = all(v).compactMap { $0 as? NSScrollView }.first {
            ($0.documentView?.frame.height ?? 0) > $0.frame.height + 20 && $0.frame.width < 400
        }
        func down(_ y: Double) async {
            if let s = bar {
                s.contentView.scroll(
                    to: NSPoint(x: 0, y: min(y, (s.documentView?.frame.height ?? 0) - s.contentView.bounds.height)))
                s.reflectScrolledClipView(s.contentView)
            }
            await rest(0.4)
        }
        say(m.opts.title.isEmpty && !m.opts.ending, "no titles to begin with")
        await down(330)
        save("names-style")
        await down(5000)
        save("names-off")
        m.opts.title = "The Archer"
        m.opts.ending = true
        m.opts.name = "Desert Archery"
        m.opts.line = "+1 555 0100"
        await rest(0.4)
        await down(5000)
        save("names-no-logo")
        if let k = CommandLine.arguments.firstIndex(of: "--logo") {
            m.use(logo: URL(fileURLWithPath: CommandLine.arguments[k + 1]))
            say(
                m.opts.logo.flatMap(Logo.read) != nil && m.error == nil,
                m.error ?? "the logo is copied: \(m.opts.logo!.lastPathComponent)")
        }
        m.use(logo: URL(fileURLWithPath: "/etc/hosts"))
        say(m.error != nil && m.opts.logo != nil, "a file that is no picture: \(m.error ?? "nothing said")")
        m.error = nil
        await rest(0.4)
        await down(5000)
        save("names-on")
    }
    /// Slows shots of the film and a clip from the library down for a moment, then makes the video and opens it all again.
    static func moments(_ m: AppModel, _ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func until(_ f: () -> Bool) async { for _ in 0..<300 where !f() { await rest(0.05) } }
        func plays(_ i: Int) async {  // As long as it says, in real time.
            b.preview.pause()
            await rest(0.6)
            b.select(i, play: true)
            let q = b.board.cuts[i]
            let e = b.board.cuts[i + 1]
            await until { b.preview.time > q + 0.1 }
            let t0 = Date()
            let p0 = b.preview.time
            await until { !b.preview.playing || b.preview.time > e - 0.15 }
            let ran = b.preview.time - p0
            let wall = Date().timeIntervalSince(t0)
            say(
                b.trouble == nil && abs(ran - wall) < 0.3,
                (b.trouble ?? "") + String(format: "       shot %d plays %.2f s in %.2f s", i + 1, ran, wall))
            b.preview.pause()
        }
        await rest(1)
        let start = b.board
        let own = start.slots.indices.filter { start.slots[$0].take.hit != nil }
        say(
            b.s.template == .vlog || b.s.template == .fast || !own.isEmpty,
            "slowed down by itself: shots \(own.map { $0 + 1 })")
        for i in own { await plays(i) }
        if let i = own.first {
            b.select(i, play: false)
            await rest(0.6)
            let x = start.slots[i].take
            b.preview.scrub(start.cuts[i] + x.film(at: x.hit!))
            await rest(0.6)
            say(
                abs(b.now - x.hit!) < 0.05,
                String(format: "the picture at the release is %.2f of the clip, it should be %.2f", b.now, x.hit!))
            save("moment-own")
            b.set(speed: 1)
            await until { b.board.slots[i].take.hit == nil && !b.busy }
            await rest(0.5)
            let y = b.board.slots[i]
            say(
                y.take.hit == nil && y.take.speed == 1 && abs(y.take.len - x.len) < 0.05,
                String(format: "set to Normal, the shot is %.1f s instead of %.1f s", y.want, x.lasts))
            b.release()
            await until { b.board.slots[i].take.hit != nil && !b.busy }
            await rest(0.5)
            say(
                b.board.slots[i].take.hit.map { abs($0 - x.hit!) < 0.06 } ?? false
                    && abs(b.board.slots[i].want - x.lasts) < 0.05,
                "and slowed down on the release again" + (b.news.map { ": " + $0 } ?? ""))
        }
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        await rest(0.4)
        say(b.board.slots == start.slots && b.board.cuts == start.cuts, "all of it can be undone")
        // Any other shot, at the picture on screen.
        let i = start.slots.indices.first { start.slots[$0].take.hit == nil && start.slots[$0].take.len > 1.2 }!
        b.select(i, play: false)
        await rest(0.6)
        let was = b.slot.take
        b.preview.scrub(b.board.cuts[i] + 0.7)
        await rest(0.4)
        let at = b.now
        b.slow(at: at)
        await until { b.board.slots[i].take.hit != nil && !b.busy }
        await rest(0.5)
        let z = b.board.slots[i]
        say(
            z.take.hit.map { abs($0 - at) < 0.02 } ?? false && z.want > (was.speed == 1 ? was.lasts + 0.8 : 1.6)
                && abs(b.board.cuts.last! - start.cuts.last! - z.want + was.lasts) < 0.03,
            String(
                format: "shot %d slows down at %.2f: %.1f s instead of %.1f s, the film %.1f s", i + 1, at, z.want,
                was.lasts, b.board.cuts.last!))
        await plays(i)
        save("moment-here")
        b.release()
        await rest(0.3)
        await until { !b.busy }
        await rest(1)
        say(b.board.slots[i].take.hit != nil, "on the release there: " + (b.news ?? "nothing said"))
        for v in b.board.speeds(was.clip) {
            b.set(speed: v)
            await until { b.board.slots[i].take.speed == v && b.board.slots[i].take.hit == nil && !b.busy }
            await rest(0.3)
            let t = b.board.slots[i].take
            if t.speed != v || t.hit != nil { say(false, "\(Pace.name(v)) after it") }
            b.slow(at: at)
            await until { b.board.slots[i].take.hit != nil && !b.busy }
            await rest(0.3)
            let u = b.board.slots[i]
            if u.take.hit == nil || abs(u.want - z.want) > 0.1 {
                say(
                    false,
                    String(format: "slow for a moment after %@ is %.2f s, not %.2f s", Pace.name(v), u.want, z.want))
            }
        }
        say(true, "back and forth between all speeds")
        // Cut so that the moment is gone, it runs evenly again.
        b.drag(b.cut, to: at - 0.1 - b.cut.b)
        b.finish()
        await until { b.board.slots[i].take.hit == nil && !b.busy }
        await rest(0.5)
        say(b.board.slots[i].take.speed == 1 && b.cut.hit == nil, "cut off before that moment, the shot runs evenly")
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        await rest(0.4)
        say(b.board.slots == start.slots, "undone")
        // From the library.
        let c = b.board.info.indices.first { k in b.board.info[k].moments.contains { $0.hit != nil } } ?? 0
        let n = b.board.slots.count
        b.browse(c, play: false)
        await until { b.open }
        b.release()
        await until { b.cut.hit != nil }
        await rest(0.3)
        let p = b.cut
        say(
            p.hit != nil && b.watching,
            String(format: "a clip from the library slows down at %.2f, %.1f s in all", p.hit ?? 0, p.length))
        b.viewer.pause()
        await rest(0.4)
        save("moment-library")
        b.viewer.scrub(p.a)
        await rest(0.5)
        b.viewer.player.play()
        await rest(0.1)
        let t0 = Date()
        let v0 = b.viewer.time
        await until { b.viewer.time > p.b - 0.1 }
        print(
            String(
                format: "       %.2f s of the clip in %.2f s, %.2f s in the film", p.b - 0.1 - v0,
                Date().timeIntervalSince(t0), Bend.film(p.b - 0.1 - p.hit!) - Bend.film(v0 - p.hit!)))
        b.viewer.pause()
        b.add()
        await until { b.board.slots.count == n + 1 }
        await rest(0.8)
        let new = b.board.slots[b.selected]
        say(
            new.take.hit == p.hit && new.take.clip == c && abs(new.want - p.length) < 0.05,
            String(format: "added, it is %.1f s", new.want))
        await plays(b.selected)
        // The titles are in the preview.
        b.preview.scrub(2)
        await rest(0.8)
        save("moment-title")
        b.preview.scrub(b.board.cuts.last! - 1.2)
        await rest(0.8)
        save("moment-ending")
        let want = b.board.cuts.last!
        let film = b.board.state
        m.keep()
        m.store.flush()
        m.opts.namedCopies = false
        let t1 = Date()
        m.make()
        for _ in 0..<1200 where m.screen != .done {
            await rest(0.1)
            if m.screen == .board {
                say(false, m.error ?? "it stopped")
                break
            }
        }
        for u in m.output?.films ?? [] {
            let d = (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0
            say(
                abs(d - want) < 0.05,
                String(
                    format: "%@ is %.2f s, the storyboard %.2f s, made in %.0f s", u.lastPathComponent, d, want,
                    Date().timeIntervalSince(t1)))
        }
        let s = m.opts
        m.opts = Settings()
        if let u = m.folder {
            m.open(u, resume: true)
            await until { m.screen == .board }
            await rest(1.5)
            say(m.board?.board.state == film, "opened again as it was")
            say(
                m.opts.title == s.title && m.opts.logo == s.logo && m.opts.ending && m.opts.line == s.line
                    && m.opts.name == s.name, "with its titles")
            say(m.store.me?.name == s.name, "the name is remembered")
        }
        // Without slow motion it is another storyboard, and this one is still there afterwards.
        let kept = m.board?.board.state
        m.opts.release = false
        say(m.waiting == nil, "with slow-mo switched off it starts afresh")
        m.start()
        await until { m.screen != .board }
        for _ in 0..<600 where m.screen != .board { await rest(0.1) }
        await rest(0.5)
        say(
            m.board?.board.slots.allSatisfy { $0.take.hit == nil } == true && m.board?.board.state != kept,
            "none of \(m.board?.board.slots.count ?? 0) shots slows down then")
        m.opts.release = true
        say(m.waiting != nil, "switched on again, the first one is waiting")
        m.start()
        await rest(1)
        for _ in 0..<600 where m.screen != .board { await rest(0.1) }
        await rest(0.5)
        say(m.board?.board.state == kept, "and is as it was")
        if let k = CommandLine.arguments.firstIndex(of: "--then") {
            m.open(URL(fileURLWithPath: CommandLine.arguments[k + 1]))
            await rest(0.5)
            for _ in 0..<300 where m.screen != .setup { await rest(0.1) }
            say(
                m.opts.title.isEmpty && m.opts.name == s.name && m.opts.logo == s.logo && m.opts.ending,
                "another folder: no title yet, but the same name, line and logo")
        }
        m.close()
    }
    /// Sets a length of one's own on the setup screen. `--custom "4 min"` is what gets typed.
    static func longer(_ m: AppModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        let a = CommandLine.arguments
        let typed = a[a.firstIndex(of: "--custom")! + 1]
        let want = typed == "Longest" ? Settings.all : Settings.length(typed) ?? 0
        guard let v = view else { return }
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        func bar() -> NSScrollView? {
            all(v).compactMap { $0 as? NSScrollView }.filter {
                ($0.documentView?.frame.height ?? 0) > $0.frame.height + 20 && $0.frame.width < 400
            }.first
        }
        func down(_ y: Double) async {
            if let s = bar() {
                s.contentView.scroll(
                    to: NSPoint(x: 0, y: min(y, (s.documentView?.frame.height ?? 0) - s.contentView.bounds.height)))
                s.reflectScrolledClipView(s.contentView)
            }
            await rest(0.4)
        }
        func field() -> NSTextField? {
            all(v).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.frame.width < 130 }
        }
        m.opts.length = 45
        await down(330)
        save("length-usual")
        say(field() == nil, "a usual length needs no field")
        m.opts.length = 240
        await down(390)
        save("length-4min")
        guard let f = field() else { return say(false, "the field is there") }
        say(f.stringValue == "4:00", "it says \(f.stringValue)")
        // Typing.
        let mid = f.convert(NSPoint(x: f.bounds.midX, y: f.bounds.midY), to: nil)
        await tap(mid)
        await rest(0.3)
        await type(typed == "Longest" ? "7:15" : typed)
        save("length-typing")
        await type("\r")
        await rest(0.4)
        say(
            m.opts.length == (typed == "Longest" ? 435 : want),
            "“\(typed)” is read as \(timecode(m.opts.length)), the field says \(field()?.stringValue ?? "")")
        save("length-typed")
        await tap(mid)
        await rest(0.3)
        await type("soon")
        await type("\r")
        await rest(0.4)
        say(m.opts.length == (typed == "Longest" ? 435 : want), "nonsense changes nothing")
        m.opts.length = Settings.all
        await rest(0.4)
        save("length-longest")
        say(field()?.stringValue == "Longest", "the longest there can be")
        let t = m.opts.template
        m.opts.template = .vlog
        await rest(0.4)
        await down(390)
        save("length-vlog")
        await down(5000)
        save("length-vlog-sound")
        m.opts.template = t
        m.opts.length = want
        await rest(0.4)
    }
    /// Works on a long film: how fast it opens, plays and changes, and whether it comes back as it was.
    static func longBoard(_ m: AppModel, _ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func done(_ f: () -> Void) async -> Double {
            let t = Date()
            f()
            while b.busy { await rest(0.01) }
            let d = Date().timeIntervalSince(t)
            while b.preview.player.currentItem?.status != .readyToPlay { await rest(0.02) }
            return d
        }
        let n = b.board.slots.count
        let long = b.board.cuts[n]
        let first = b.board.state
        await rest(1.5)
        save("long-board")
        say(b.trouble == nil, b.trouble ?? "\(n) shots, \(timecode(long))\(b.note.map { ": " + $0 } ?? "")")
        print("       memory \(memory()) MB")
        for _ in 0..<600 where b.board.slots.contains(where: { b.faces[$0.take] == nil }) { await rest(0.1) }
        await pictures(b, "of all shots")
        print("       memory with all pictures \(memory()) MB")
        // It plays from anywhere, and across cuts.
        for i in [0, n / 2, n - 2] {
            b.select(i, play: false)
            await rest(0.6)
            let t = b.preview.time
            b.toggle()
            await rest(2.5)
            say(
                b.rolling && b.preview.time > t + 1.6,
                String(format: "plays from %@, %.1f s in 2.5 s", timecode(t), b.preview.time - t))
            b.toggle()
            await rest(0.2)
        }
        save("long-middle")
        b.select(n / 2, play: false)
        await rest(1)
        var took: [(String, Double)] = []
        took.append(("move", await done { b.move(n / 2, to: n / 2 - 2) }))
        await rest(0.5)
        say(b.board.slots.count == n && b.trouble == nil, "a shot is moved")
        took.append(("remove", await done { b.remove() }))
        await rest(0.5)
        say(
            b.board.slots.count == max(3, n - 1),
            "one is taken out, the film is \(timecode(b.board.cuts.last!))\(b.news.map { ": " + $0 } ?? "")")
        await rest(1.5)
        took.append(("swap", await done { b.swap() }))
        await rest(0.5)
        b.browse(0, play: false)
        await rest(1)
        took.append(("add", await done { b.add() }))
        await rest(0.5)
        say(b.board.slots.count == max(4, n) && b.trouble == nil, "a clip is added\(b.news.map { ": " + $0 } ?? "")")
        let was = b.board.slots
        took.append(("another", await done { b.another() }))
        await rest(1)
        say(
            b.board.slots != was || b.news != nil,
            "another version: \(b.board.slots.count) shots, \(timecode(b.board.cuts.last!)), \(b.board.slots.filter { x in !was.contains { $0.take.overlaps(x.take) } }.count) of them new\(b.news.map { ", " + $0 } ?? "")"
        )
        save("long-another")
        for i in 0..<12 {
            let j = i % (b.board.slots.count - 1)
            _ = await done { b.move(j, to: j + 1) }
        }
        let steps = b.saved.past.count
        let big = (try? JSONEncoder().encode(b.saved).count) ?? 0
        m.keep()
        let t = Date()
        m.store.flush()
        say(
            m.store.flush() == nil && steps >= 10,
            String(
                format: "saved with %d steps, %.1f MB in %.2f s", steps, Double(big) / 1e6, Date().timeIntervalSince(t))
        )
        while b.undoable { b.undo() }
        await rest(1)
        say(b.board.state == first, "everything undone, it is the first film")
        took.append(
            (
                "undo",
                await done {
                    b.move(0, to: 1)
                    while b.busy { break }
                }
            ))
        _ = await done { b.undo() }
        await rest(0.5)
        print(
            "       seconds:", took.map { String(format: "%@ %.2f", $0.0, $0.1) }.joined(separator: ", "),
            "memory \(memory()) MB")
        say(took.allSatisfy { $0.1 < 3 }, "nothing takes longer than three seconds")
        // Gone on with later.
        m.keep()
        m.store.flush()
        let film = b.board.state
        if let u = m.folder {
            m.open(u)
            while m.screen != .setup { await rest(0.05) }
            await rest(0.5)
            let t = Date()
            m.start()
            while m.screen != .board { await rest(0.02) }
            say(
                m.board?.board.state == film,
                String(format: "opened again as it was, in %.1f s", Date().timeIntervalSince(t)))
            await rest(1)
            save("long-reopened")
        }
        if CommandLine.arguments.contains("--make"), let want = m.board?.board.cuts.last {
            m.opts.namedCopies = false
            let t = Date()
            var most = 0
            m.make()
            await rest(0.5)
            while m.screen == .working {
                most = max(most, memory())
                await rest(0.5)
            }
            say(
                m.output != nil && m.error == nil,
                m.error ?? String(format: "made in %.0f s, at most %d MB of memory", Date().timeIntervalSince(t), most))
            await rest(2.5)
            save("long-done")
            for f in m.output?.films ?? [] {
                let a = AVURLAsset(url: f)
                let d = (try? await a.load(.duration).seconds) ?? 0
                let l = (try? await a.loadTracks(withMediaType: .audio).first?.load(.timeRange).duration.seconds) ?? 0
                say(
                    abs(d - want) < 0.05 && abs(l - want) < 0.05,
                    String(
                        format: "%@: %.2f s, sound %.2f s, wanted %.2f s, %@", f.lastPathComponent, d, l, want,
                        bytes(Double((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0))))
            }
        }
        m.close()
    }
    static func memory() -> Int {
        var i = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &i) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n)
            }
        }
        return Int(i.phys_footprint / 1_000_000)
    }
    /// Changes a few shots and quits, or is stopped dead a moment after the last change as in a crash.
    static func leave(_ m: AppModel, _ b: BoardModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func done() async {
            while b.busy { await rest(0.02) }
            await rest(0.5)
        }
        say(m.kept == .yes, "the first storyboard is saved")
        try? JSONEncoder().encode(b.saved).write(to: dir.appendingPathComponent("first.json"))
        m.opts.name = "Some Rider"
        b.move(1, to: 3)
        await done()
        b.browse(1, play: false)
        await rest(0.5)
        b.add()
        await done()
        b.select(4, play: false)
        b.pin()
        await done()
        b.nudge(to: -0.2)
        await rest(1)
        await done()
        b.swap()
        await done()
        b.select(2, play: false)
        await rest(1.5)
        say(m.kept == .yes && b.edited, "after five changes, it says Saved")
        save("keep-saved")
        if CommandLine.arguments.contains("--crash") {
            b.move(0, to: 4)
            while b.busy { await rest(0.01) }
            try? JSONEncoder().encode(b.saved).write(to: dir.appendingPathComponent("last.json"))
            await rest(0.15)
            fflush(stdout)
            kill(getpid(), SIGKILL)
        }
        try? JSONEncoder().encode(b.saved).write(to: dir.appendingPathComponent("last.json"))
        print("quitting")
        fflush(stdout)
        NSApp.terminate(nil)
        await rest(5)
        say(false, "it quits without asking")
        exit(1)
    }
    /// Goes on with that storyboard from the start screen.
    static func goOn(_ m: AppModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func file(_ n: String) -> Saved? {
            (try? Data(contentsOf: dir.appendingPathComponent(n + ".json"))).flatMap {
                try? JSONDecoder().decode(Saved.self, from: $0)
            }
        }
        func until(_ s: AppModel.Screen) async -> Double {
            let t = Date()
            while m.screen != s, Date().timeIntervalSince(t) < 60 { await rest(0.02) }
            return Date().timeIntervalSince(t)
        }
        guard let last = file("last"), let first = file("first"), let v = view else {
            return say(false, "the files of the first part are there")
        }
        let crash = CommandLine.arguments.contains("--crash")
        if CommandLine.arguments.contains("--small") { v.window?.setContentSize(NSSize(width: 1080, height: 720)) }
        for _ in 0..<60 where m.recent.isEmpty { await rest(0.05) }
        await rest(0.5)
        save("keep-start")
        say(
            m.recent.count == 1 && m.recent[0].here && m.recent[0].picture != nil,
            "the start screen offers \(m.recent.map { "\($0.p.name): \($0.p.last.map(Recents.about) ?? "")" })")
        await tap(NSPoint(x: v.bounds.midX, y: 140))
        let quick = await until(.board)
        guard let b = m.board else { return say(false, "a click opens it: \(m.error ?? "nothing happened")") }
        say(true, String(format: "a click opens it in %.1f s", quick))
        let got = b.saved
        say(got.now.film == last.now.film, "the shots, cuts and music are the same")
        say(crash || got.now.at == last.now.at, "shot \(b.selected + 1) is selected again")
        say(got.past == last.past, "with \(got.past.count) steps to undo")
        say(m.opts.name == "Some Rider" && m.opts.length == 20, "and the settings")
        await rest(1.5)
        await pictures(b, "after opening")
        say(b.trouble == nil && m.error == nil && b.note == nil, b.trouble ?? m.error ?? b.note ?? "no trouble")
        save("keep-board")
        b.preview.pause()
        let t = b.preview.time
        b.toggle()
        await rest(2)
        say(b.rolling && b.preview.time > t + 0.8, "it plays")
        b.preview.pause()
        await rest(0.3)
        var steps = 0
        while b.undoable {
            key("z", 6, .command)
            steps += 1
            await rest(0.5)
            if steps > 20 { break }
        }
        say(
            b.board.state == first.now.film && steps == last.past.count, "Command-Z \(steps) times gives the first film"
        )
        b.move(0, to: 2)
        while b.busy { await rest(0.02) }
        await rest(0.6)
        let mine = b.board.state
        // Another length, and back.
        withAnimation { m.screen = .setup }
        await rest(1)
        save("keep-setup")
        say(m.waiting?.shots == b.board.slots.count, "the setup screen offers to continue")
        m.opts.length = 30
        say(m.waiting == nil, "but not for another length")
        m.start()
        _ = await until(.board)
        say(
            m.board?.board.cuts.last ?? 0 > 25 && m.project?.films.count == 2,
            "a new length has a storyboard of its own")
        await rest(0.5)
        m.screen = .setup
        m.opts.length = 20
        m.start()
        await rest(0.1)
        _ = await until(.board)
        say(m.board?.board.state == mine, "back to 20 s, the changes made there are still there")
        await rest(0.5)
        m.screen = .setup
        m.opts.look = .golden
        m.start()
        _ = await until(.board)
        await rest(0.5)
        say(
            m.store.projects().first?.last?.s.look == .golden && m.board?.board.state == mine,
            "a new look is kept with the same shots")
        m.screen = .setup
        m.opts.template = .fast
        m.start()
        _ = await until(.board)
        await rest(0.5)
        m.screen = .setup
        m.opts.template = .epic
        await rest(0.3)
        m.start(over: true)
        await rest(0.1)
        _ = await until(.board)
        await rest(0.5)
        say(
            m.board.map {
                zip($0.board.slots, first.now.film.slots).allSatisfy {
                    $0.take.clip == $1.take.clip && abs($0.take.a - $1.take.a) < 0.1 && !$0.pinned
                } && $0.board.slots.count == first.now.film.slots.count
            } == true && m.board?.edited == false && m.project?.films.count == 3,
            "Start Over gives the first film again")
        // Whatever goes wrong with the disk is said, and quitting asks.
        if let b = m.board, let p = m.project {
            let u = m.store.root.appendingPathComponent(p.id)
            let fm = FileManager.default
            try? fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: u.path)
            b.move(0, to: 1)
            while b.busy { await rest(0.02) }
            await rest(1)
            say(m.unsafe != nil && m.unsaved, m.unsafe ?? "a locked disk goes unnoticed")
            save("keep-unsafe")
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
            b.move(1, to: 2)
            while b.busy { await rest(0.02) }
            await rest(1)
            say(m.kept == .yes && !m.unsaved, "and it is saved once that is over")
        }
        if CommandLine.arguments.contains("--make"), let want = m.board?.board.cuts.last {
            m.opts.namedCopies = false
            m.opts.youtube = false
            m.make()
            _ = await until(.done)
            await rest(1)
            say(m.output?.films.count == 2, String(format: "the video is made from it (%.1f s wanted)", want))
            if let f = m.output?.films.first { print("film", f.path) }
            m.reopen()
            await rest(0.5)
        }
        // The folder goes away.
        if let r = m.recent.first, let f = m.folder {
            let away = f.deletingLastPathComponent().appendingPathComponent(f.lastPathComponent + " moved")
            try? FileManager.default.moveItem(at: f, to: away)
            m.resume(r)
            _ = await until(.board)
            await rest(0.5)
            say(
                m.folder?.lastPathComponent == away.lastPathComponent && m.error == nil,
                "a renamed folder is followed: \(m.folder?.lastPathComponent ?? "")")
            let gone = f.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
                "elsewhere-" + UUID().uuidString)
            try? FileManager.default.copyItem(at: away, to: gone)
            try? FileManager.default.removeItem(at: away)
            m.look()
            await rest(1)
            if let r = m.recent.first {
                m.resume(r)
                await rest(1)
                say(m.screen == .start && m.error != nil && !r.here, m.error ?? "nothing said")
                save("keep-gone")
            }
            m.open(gone)
            _ = await until(.setup)
            await rest(0.5)
            say(
                m.waiting != nil && m.project?.films.count == 3,
                "the folder chosen where it is now brings the storyboards back")
            m.start()
            _ = await until(.board)
            await rest(0.5)
            say(m.board != nil, "and they open")
            await rest(0.3)
            if let r = m.recent.first {
                m.forget(r)
                await rest(0.5)
                say(m.recent.isEmpty && m.store.projects().isEmpty, "forgotten, it is off the list")
            }
            try? FileManager.default.moveItem(at: gone, to: f)
            // Only named copies, no film: nothing to go on with later, so nothing is kept.
            if CommandLine.arguments.contains("--make") {
                m.open(f)
                _ = await until(.setup)
                m.opts.landscape = false
                m.opts.vertical = false
                m.opts.namedCopies = true
                m.start()
                _ = await until(.done)
                await rest(1)
                m.store.flush()
                say(
                    m.screen == .done
                        && (try? FileManager.default.contentsOfDirectory(atPath: m.store.root.path))?.allSatisfy {
                            ["me.json", "logos"].contains($0)
                        } == true, "without a film, nothing is kept but the name")
            }
        }
        exit(0)
    }
    /// The ways back to the storyboard once a video is made.
    static func tour(_ m: AppModel) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        func until(_ s: AppModel.Screen) async -> Double {
            let t = Date()
            while m.screen != s, Date().timeIntervalSince(t) < 60 { await rest(0.05) }
            return Date().timeIntervalSince(t)
        }
        let was = m.board?.board.slots
        m.reopen()
        await rest(1.5)
        say(m.screen == .board && m.board?.board.slots == was, "Change Shots shows the same shots")
        save("tour-reopened")
        m.screen = .setup
        m.opts.look = .mono
        m.start()
        let back = await until(.board)
        await rest(1.5)
        say(m.board?.board.slots == was, String(format: "a new look keeps the shots (%.1f s)", back))
        if let b = m.board { await pictures(b, "in the new look") }
        save("tour-mono")
        if let b = m.board {
            let c = b.slot.take.clip
            b.skip()
            await rest(1.2)
            say(!b.board.slots.contains { $0.take.clip == c }, "Skip Clip leaves the clip out")
            await rest(1.5)
            await pictures(b, "after skipping")
            save("tour-skipped")
            b.unskip()
            await rest(0.8)
            say(b.board.skipped.isEmpty, "Allow Again brings it back")
        }
        m.screen = .setup
        m.opts.length = 30
        m.start()
        say(!m.plan.contains(.look), "the footage isn't watched again")
        let quick = await until(.board)
        say(m.board?.board.cuts.last ?? 0 > 25, String(format: "a new length gives a new storyboard (%.1f s)", quick))
        m.screen = .setup
        m.opts.review = false
        m.start()
        _ = await until(.done)
        say(m.screen == .done && m.board != nil && m.error == nil, "without checking, it goes straight to the video")
    }
    /// Goes through the storyboard by keyboard, then makes the video.
    static func board(_ m: AppModel, _ b: BoardModel, quick: Bool = false) async {
        func say(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "WRONG ", what) }
        if quick {
            await rest(1)
            if CommandLine.arguments.contains("--cut-only") { await cutting(b) } else { await arrange(b) }
            m.close()
            exit(0)
        }
        let first = b.board.slots
        await rest(1)
        await pictures(b, "at first")
        say(!b.options.isEmpty, "\(b.options.count) other shots offered")
        key("\u{F703}", 124)
        key("\u{F703}", 124)
        await rest(0.6)
        say(b.selected == 2, "right arrow moves to shot \(b.selected + 1)")
        say(b.preview.playing && !b.preview.whole, "it plays that shot")
        save("board-2")
        let last = b.board.cuts[3]
        for _ in 0..<160 where b.preview.playing { await rest(0.05) }
        await rest(0.3)
        say(
            !b.preview.playing && b.selected == 2 && abs(b.preview.time - last) < 0.12,
            String(format: "and stops at its end (%.2f of %.2f)", b.preview.time, last))
        key("s", 1)
        await rest(1.5)
        say(b.board.slots[2].take != first[2].take, "S swaps it")
        say(
            b.board.slots.enumerated().allSatisfy { $0.offset == 2 || $0.element == first[$0.offset] },
            "nothing else changed")
        save("board-swap")
        key("p", 35)
        await rest(0.3)
        say(b.board.slots[2].pinned, "P pins it")
        let far = min(4, first.count - 1)
        b.select(far, play: false)
        await rest(0.8)
        if let o = b.options.last {
            b.use(o)
            await rest(1)
            say(b.board.slots[far].take == o && b.board.slots[far].pinned, "a chosen shot is used and pinned")
        }
        let mid = b.board.slots
        b.another()
        await rest(1.5)
        say(b.board.slots[2] == mid[2] && b.board.slots[far] == mid[far], "another version keeps pinned shots")
        say(b.board.slots != mid, "and changes others")
        save("board-another")
        let n = b.board.slots.count
        b.select(1, play: false)
        await rest(0.6)
        key("\u{7F}", 51)
        await rest(1.2)
        say(b.board.slots.count == n - 1, "Delete takes a shot out")
        key("z", 6, .command)
        await rest(1)
        say(b.board.slots.count == n, "Command-Z brings it back")
        b.select(0, play: false)
        await rest(1)
        let t0 = Date()
        let p0 = b.preview.time
        key(" ", 49)
        await rest(4)
        let ran = b.preview.time - p0
        let wall = Date().timeIntervalSince(t0)
        say(b.rolling && ran > wall - 1, String(format: "Space plays the film: %.1f s of film in %.1f s", ran, wall))
        if ran < 1 {
            let q = b.preview.player
            print(
                "       player", q.status.rawValue, "item", q.currentItem?.status.rawValue ?? -1,
                q.currentItem?.error ?? "no error", "state", q.timeControlStatus.rawValue,
                q.reasonForWaitingToPlay?.rawValue ?? "", "whole", b.preview.whole, "at", b.preview.time, "key window",
                view?.window?.isKeyWindow ?? false)
        }
        say(b.selected == b.board.cuts.lastIndex { $0 <= b.preview.time }, "the selection follows")
        save("board-playing")
        b.preview.pause()
        await rest(0.5)
        b.select(1, play: false)
        b.swap()
        await rest(1)
        b.undo()
        b.toggle()
        await rest(1.5)
        say(b.rolling, "Play pressed while a change is loading isn't lost")
        b.tall = true
        await rest(1.5)
        save("board-tall")
        say(b.trouble == nil, b.trouble ?? "no preview trouble")
        b.tall = false
        await rest(0.5)
        await arrange(b)
        while b.undoable {
            b.undo()
            await rest(0.3)
        }
        await cutting(b)
        b.browse(min(1, books - 1), play: false)
        await rest(1)
        b.add()
        await rest(1.2)
        let want = b.board.shots.map(\.start)
        m.make()
        await rest(3)
        if CommandLine.arguments.contains("--cancel-make") {
            await m.stop()
            await rest(1)
            say(
                m.screen == .board && m.board?.board.shots.map(\.start) == want,
                "cancelling the video comes back to the same shots")
            m.close()
            exit(0)
        }
    }
}

private func + (a: NSPoint, b: NSPoint) -> NSPoint { NSPoint(x: a.x + b.x, y: a.y + b.y) }
private func - (a: NSPoint, b: NSPoint) -> NSPoint { NSPoint(x: a.x - b.x, y: a.y - b.y) }
