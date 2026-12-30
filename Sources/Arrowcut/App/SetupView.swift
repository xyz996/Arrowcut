import SwiftUI

// MARK: Setup

struct SetupView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(m.folder?.lastPathComponent ?? "").font(.system(size: 24, weight: .bold).width(.expanded))
                            .lineLimit(1)
                        Text("\(m.clips.count) clips, \(timecode(m.footage)) of footage").foregroundStyle(Ink.dim).font(
                            .system(size: 13)
                        ).monospacedDigit()
                        if !m.bad.isEmpty {
                            Label("\(m.bad.count) can't be opened", systemImage: "exclamationmark.triangle").font(
                                .system(size: 13)
                            ).foregroundStyle(Ink.hot).help(m.bad.joined(separator: "\n"))
                        }
                        Spacer()
                        Button("Change Folder") { m.choose() }.buttonStyle(QuietButton())
                    }
                    Compare()
                    Looks()
                    Strip()
                }.padding(EdgeInsets(top: 44, leading: 28, bottom: 18, trailing: 24))
                ScrollView { Options().padding(EdgeInsets(top: 48, leading: 24, bottom: 24, trailing: 24)) }
                    .scrollIndicators(.never).frame(width: 372).background(Ink.panel)
            }
            Footer()
        }
    }
}

/// Original on the left, graded on the right, with a divider to drag.
struct Compare: View {
    @EnvironmentObject var m: AppModel
    @State private var x = 0.34
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let h = g.size.height
            ZStack(alignment: .leading) {
                ZStack {
                    Pic(cg: m.hero).blur(radius: 40).opacity(0.35)
                    Pic(cg: m.graded ?? m.hero, fill: false)
                }.frame(width: w, height: h)
                if m.opts.look != .none {
                    ZStack {
                        Ink.bg
                        Pic(cg: m.hero).blur(radius: 40).opacity(0.35)
                        Pic(cg: m.hero, fill: false)
                    }.frame(width: w, height: h).clipped()
                        .mask(alignment: .leading) { Rectangle().frame(width: w * x) }
                    Rectangle().fill(.white).frame(width: 2).offset(x: w * x - 1)
                    Image(systemName: "chevron.left.chevron.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black).frame(width: 34, height: 34).background(.white, in: .circle).offset(
                            x: w * x - 17)
                    HStack {
                        Text("Original")
                        Spacer()
                        Text(m.opts.look.name)
                    }.font(.system(size: 12, weight: .semibold)).shadow(color: .black.opacity(0.8), radius: 4).padding(
                        14
                    ).frame(height: h, alignment: .bottom)
                }
            }
            .frame(width: w, height: h).background(Color.black).clipShape(.rect(cornerRadius: 14)).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { x = clamp($0.location.x / w, 0.03, 0.97) })
            .accessibilityElement(children: .ignore).accessibilityLabel("Preview of the \(m.opts.look.name) look")
        }.frame(minHeight: 220)
    }
}

struct Looks: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ForEach(Look.allCases) { l in
                    let on = m.opts.look == l
                    Button {
                        m.opts.look = l
                    } label: {
                        VStack(spacing: 6) {
                            Color.clear.frame(height: 58).overlay { Pic(cg: m.swatches[l] ?? m.hero) }.clipShape(
                                .rect(cornerRadius: 8)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Ink.hot : .clear, lineWidth: 2.5)
                            }
                            Text(l.name).font(.system(size: 11.5, weight: on ? .semibold : .regular)).foregroundStyle(
                                on ? Ink.text : Ink.dim
                            ).lineLimit(1).minimumScaleFactor(0.85)
                        }.contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 12) {
                Text("Strength").foregroundStyle(Ink.dim)
                Slider(value: $m.opts.strength, in: 0.2...1).disabled(m.opts.look == .none).accessibilityLabel(
                    "Look strength")
                Text("\(Int(m.opts.strength * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            }.font(.system(size: 12.5))
        }
    }
}

struct Strip: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(m.clips.enumerated()), id: \.element.id) { i, c in
                    Button {
                        m.picked = i
                    } label: {
                        Color.clear.frame(width: 84, height: 54).overlay { Pic(cg: c.thumb) }.clipShape(
                            .rect(cornerRadius: 6)
                        )
                        .overlay(alignment: .bottomTrailing) {
                            Text(timecode(c.duration)).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                .padding(.horizontal, 4).background(.black.opacity(0.65), in: .rect(cornerRadius: 3))
                                .padding(3)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 6).strokeBorder(
                                .white.opacity(m.picked == i ? 0.95 : 0), lineWidth: 2)
                        }
                    }.buttonStyle(.plain).help(c.url.lastPathComponent).accessibilityLabel(
                        "Preview \(c.url.lastPathComponent)")
                }
            }
        }.scrollIndicators(.never)
    }
}

struct Footer: View {
    @EnvironmentObject var m: AppModel
    @State private var ask = false
    var body: some View {
        let film = m.waiting
        HStack(spacing: 16) {
            if let e = m.error {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Ink.hot).lineLimit(2)
            } else if let film {
                Label(
                    "Your storyboard for this style and length: \(film.shots) shots, \(timecode(film.seconds)), \(Recents.day.string(from: film.used))",
                    systemImage: "rectangle.grid.2x2"
                ).foregroundStyle(Ink.dim).lineLimit(1)
            } else {
                Label {
                    Text(
                        m.ready
                            ? "Saves to \(m.folder?.lastPathComponent ?? "")/output. Your originals are never changed."
                            : "Turn on at least one thing to make.")
                } icon: {
                    Image(systemName: "folder")
                }.foregroundStyle(Ink.dim)
            }
            Spacer()
            if let film {
                Button("Start Over") { if film.edited { ask = true } else { m.start(over: true) } }.buttonStyle(
                    QuietButton()
                ).help("Let the app choose the shots again from the beginning")
            }
            Button {
                m.start()
            } label: {
                Label(film == nil ? "Start" : "Continue", systemImage: "play.fill")
            }.buttonStyle(BigButton()).keyboardShortcut(.return, modifiers: .command).disabled(!m.ready)
        }.font(.system(size: 13)).padding(.horizontal, 28).frame(height: 76).background(Ink.bg).overlay(alignment: .top)
        { Ink.line.frame(height: 1) }
        .alert("Start over?", isPresented: $ask) {
            Button("Start Over", role: .destructive) { m.start(over: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The shots you changed for this style and length will be replaced by a new storyboard.")
        }
    }
}
