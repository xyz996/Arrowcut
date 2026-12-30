import SwiftUI

struct Options: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Section(title: "What to make") {
                VStack(spacing: 0) {
                    Pick("Landscape video", "16:9 for YouTube", "rectangle", $m.opts.landscape)
                    Pick("Vertical video", "9:16 for Shorts and Reels", "rectangle.portrait", $m.opts.vertical)
                    Pick("Named clips", "Copies named by what they show", "tag", $m.opts.namedCopies)
                    Pick("Colored clips", "Every full clip with the look, slower", "paintpalette", $m.opts.coloredClips)
                    Pick(
                        "YouTube files", "Titles, description, tags, thumbnails", "text.document", $m.opts.youtube,
                        last: true)
                }
            }
            if m.opts.makesFilm {
                Section(title: "Editing style") {
                    ForEach(Template.allCases) { t in
                        TemplateRow(t: t, on: m.opts.template == t) { m.opts.template = t }
                    }
                    LengthRow()
                    HStack {
                        Text("Quality").foregroundStyle(Ink.dim)
                        Spacer()
                        Picker("Quality", selection: $m.opts.fourK) {
                            Text("1080p").tag(false)
                            Text("4K").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 212)
                    }.font(.system(size: 13))
                    if m.opts.template.slows {
                        Pick("Slow-mo on release", "Best shots slow as the arrow leaves", "tortoise", $m.opts.release)
                    }
                    Pick(
                        "Check the shots first", "Swap, cut or rearrange them first", "rectangle.grid.2x2",
                        $m.opts.review, last: true)
                }
                Section(title: "Sound") {
                    HStack(spacing: 10) {
                        Image(systemName: m.opts.usesMusic ? "music.note" : "waveform").foregroundStyle(Ink.hot).frame(
                            width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                m.opts.customMusic?.deletingPathExtension().lastPathComponent ?? m.opts.template.track?
                                    .title ?? "Natural sound only"
                            ).lineLimit(1)
                            Text(
                                m.opts.customMusic != nil
                                    ? "Your own track"
                                    : m.opts.template.track != nil ? "Kevin MacLeod, free with credit" : "No music"
                            ).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                        }
                        Spacer()
                        if m.opts.customMusic != nil {
                            Button("Reset") { m.opts.customMusic = nil }.buttonStyle(QuietButton())
                        } else {
                            Button("Use Mine") { m.chooseMusic() }.buttonStyle(QuietButton())
                        }
                    }.font(.system(size: 13))
                    if m.opts.template == .vlog {
                        Toggle("Quiet music under your own sound", isOn: $m.opts.music).toggleStyle(.checkbox).font(
                            .system(size: 13))
                    } else if m.opts.usesMusic {
                        Toggle("Keep the sound from the clips underneath", isOn: $m.opts.naturalSound).toggleStyle(
                            .checkbox
                        ).font(.system(size: 13))
                    }
                }
            }
            if m.opts.makesFilm {
                Section(title: "Titles") {
                    Entry("Opening title", $m.opts.title)
                    if !m.opts.title.trimmed.isEmpty {
                        Text(
                            m.opts.name.trimmed.isEmpty
                                ? "Shown over the first seconds."
                                : "Shown over the first seconds, with your name under it."
                        ).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                    }
                    Pick(
                        "End card", "Logo, name and a line over the ending", "person.text.rectangle", $m.opts.ending,
                        last: true)
                    if m.opts.ending {
                        LogoRow()
                        Entry("Line under your name", $m.opts.line)
                        Text(
                            m.opts.name.trimmed.isEmpty && m.opts.logo == nil && m.opts.line.trimmed.isEmpty
                                ? "Add a logo, your name below or a line, or there will be nothing to show."
                                : "Such as your channel, phone number or website."
                        ).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                    }
                }
            }
            if m.opts.youtube || m.opts.makesFilm {
                Section(title: "Your details") {
                    Entry("Your name or channel", $m.opts.name)
                    Entry("What is this video about?", $m.opts.topic)
                    Text("Optional. Used for titles, file names and the YouTube text.").font(.system(size: 11.5))
                        .foregroundStyle(Ink.dim)
                }
            }
        }
    }
    private func Entry(_ p: String, _ b: Binding<String>) -> some View {
        TextField(p, text: b, prompt: Text(p).foregroundStyle(Ink.dim)).textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 36).background(Ink.raised, in: .rect(cornerRadius: 8))
    }
    private func Pick(_ t: String, _ d: String, _ i: String, _ b: Binding<Bool>, last: Bool = false) -> some View {
        Toggle(isOn: b) {
            HStack(spacing: 12) {
                Image(systemName: i).font(.system(size: 15)).foregroundStyle(b.wrappedValue ? Ink.hot : Ink.dim).frame(
                    width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 13, weight: .medium))
                    Text(d).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                }
                Spacer()
            }
        }.toggleStyle(.switch).controlSize(.small).padding(.vertical, 9).overlay(alignment: .bottom) {
            if !last { Ink.line.frame(height: 1) }
        }
    }
}

/// The logo for the end card.
struct LogoRow: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Ink.raised)
                if let l = m.opts.logo.flatMap(Logo.read) {
                    Image(decorative: l, scale: 1).resizable().scaledToFit().padding(5)
                } else {
                    Image(systemName: "photo").foregroundStyle(Ink.dim)
                }
            }.frame(width: 56, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.opts.logo == nil ? "No logo" : "Your logo")
                Text("See-through looks best").font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
            if m.opts.logo != nil {
                Button("Remove") { m.opts.logo = nil }.buttonStyle(QuietButton())
            } else {
                Button("Add Logo") { m.chooseLogo() }.buttonStyle(QuietButton())
            }
        }.font(.system(size: 13)).contentShape(.rect)
            .dropDestination(for: URL.self) { u, _ in
                guard let f = u.first else { return false }
                m.use(logo: f)
                return true
            }
    }
}

/// A few usual lengths, or any other: typed, or one of the round ones.
struct LengthRow: View {
    @EnvironmentObject var m: AppModel
    static let usual = [20.0, 30, 45, 60],
        round: [(String, Double)] = [
            ("2 min", 120), ("4 min", 240), ("10 min", 600), ("30 min", 1800), ("Longest", Settings.all),
        ]
    @AppStorage("length") private var last = 240.0  // the length of one's own that was used before
    @State private var text = ""
    @FocusState private var focus: Bool
    private var own: Bool { !Self.usual.contains(m.opts.length) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Length").foregroundStyle(Ink.dim)
            Picker(
                "Length",
                selection: Binding {
                    own ? -1 : m.opts.length
                } set: {
                    m.opts.length = $0 > 0 ? $0 : last
                }
            ) {
                ForEach(Self.usual, id: \.self) { Text($0 < 60 ? "\(Int($0)) s" : "1 min").tag($0) }
                Text("Custom").tag(-1.0)
            }.pickerStyle(.segmented).labelsHidden()
            if own {
                HStack(spacing: 10) {
                    TextField("Length", text: $text, prompt: Text("4:00").foregroundStyle(Ink.dim)).textFieldStyle(
                        .plain
                    ).font(.system(size: 17, weight: .semibold)).monospacedDigit().multilineTextAlignment(.center)
                        .focused($focus).onSubmit {
                            read()
                            focus = false
                        }.onChange(of: focus) { if focus { choose() } else { read() } }
                        .frame(width: 104, height: 36).background(Ink.raised, in: .rect(cornerRadius: 8)).overlay {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(
                                focus ? Ink.hot.opacity(0.9) : .clear, lineWidth: 1.5)
                        }
                        .help("Minutes and seconds, such as 4:30. For hours, 1:05:00. A plain number means minutes.")
                    Text(cost).font(.system(size: 11.5)).foregroundStyle(Ink.dim).fixedSize(
                        horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    ForEach(Self.round, id: \.1) { name, t in
                        let on = m.opts.length == t
                        Button {
                            focus = false
                            m.opts.length = t
                        } label: {
                            Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity)
                                .frame(height: 28).foregroundStyle(on ? Color.black.opacity(0.88) : Ink.text)
                                .background(on ? Ink.hot : Ink.raised, in: .rect(cornerRadius: 7)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).help(
                            t == Settings.all ? "As long as there is something good to show" : "\(name) long")
                    }
                }
                if let hint {
                    Text(hint).font(.system(size: 11.5)).foregroundStyle(Ink.dim).fixedSize(
                        horizontal: false, vertical: true)
                }
                if vlog { Button("Use the Vlog Style") { m.opts.template = .vlog }.buttonStyle(QuietButton()) }
            }
        }.font(.system(size: 13))
            .onChange(of: m.opts.length, initial: true) {
                if own { last = m.opts.length }
                if !focus { text = shown }
            }
    }
    private var shown: String { m.opts.length == Settings.all ? "Longest" : timecode(m.opts.length) }
    /// A click into the field takes hold of all of it, so that typing replaces the old length. Dragging still chooses a part.
    private func choose() {
        let at = NSEvent.mouseLocation
        Task { @MainActor in
            repeat { try? await Task.sleep(for: .milliseconds(100)) } while NSEvent.pressedMouseButtons & 1 != 0
            let now = NSEvent.mouseLocation
            guard focus, hypot(now.x - at.x, now.y - at.y) < 4 else { return }
            for w in NSApp.windows {
                if let e = w.firstResponder as? NSTextView, e.isFieldEditor, e.string == shown { e.selectAll(nil) }
            }
        }
    }
    /// A length that can't be read changes nothing.
    private func read() {
        if text != shown, let t = Settings.length(text) { m.opts.length = t }
        text = shown
    }
    /// How long the film can get with this folder.
    private var most: Double { m.good ?? m.footage }
    private var vlog: Bool { m.opts.template != .vlog && min(m.opts.length, most) >= 300 }
    private var cost: String {
        let t = min(m.opts.length, most)
        let wait = Renderer.time(t, m.opts)
        return
            "\(m.opts.length == Settings.all || m.opts.length > most ? "Up to \(timecode(t)).\n" : "")About \(wait < 90 ? "a minute" : "\(Int((wait / 60).rounded())) minutes") to make, \(bytes(Renderer.size(t, m.opts)))."
    }
    private var hint: String? {
        if m.opts.length != Settings.all, m.opts.length > most {
            return m.good == nil
                ? "This folder has \(timecode(m.footage)) of footage, so the video will be shorter than that."
                : "This folder has \(timecode(most)) of good footage, so the video will be about that long."
        }
        if vlog { return "For long videos the Vlog style works best: your day in order, with your own sound in front." }
        if m.opts.vertical, min(m.opts.length, most) > 180 {
            return "The vertical video will be too long for YouTube Shorts, which end at 3 minutes."
        }
        return nil
    }
}

/// Shows the real cutting rhythm of each style as a strip of shots.
struct TemplateRow: View {
    let t: Template, on: Bool, tap: () -> Void
    private var cuts: [Double] {
        var o: [Double] = []
        var x = 0.0
        while x < 30 {
            let w = t.pace(x / 30)
            o.append(w)
            x += w
        }
        return o
    }
    var body: some View {
        Button(action: tap) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(t.name).font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.hot) }
                }
                Text(t.blurb).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                GeometryReader { g in
                    let c = cuts
                    let all = c.reduce(0, +)
                    let gap = 2.0
                    let w = g.size.width - gap * Double(c.count - 1)
                    HStack(spacing: gap) {
                        ForEach(c.indices, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 1.5).fill(on ? Ink.hot : Color.white.opacity(0.28)).frame(
                                width: w * c[i] / all)
                        }
                    }
                }.frame(height: 7).accessibilityHidden(true)
            }.padding(12).background(Ink.raised.opacity(on ? 1 : 0.5), in: .rect(cornerRadius: 10)).overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Ink.hot.opacity(0.9) : .clear, lineWidth: 1.5)
            }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
