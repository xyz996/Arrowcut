import AVKit
import SwiftUI

struct WorkView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let p = m.overall
        VStack(spacing: 24) {
            Color.black.overlay { Pic(cg: m.live).blur(radius: 50).opacity(0.4) }.overlay {
                Pic(cg: m.live, fill: false)
            }
            .clipShape(.rect(cornerRadius: 16)).accessibilityHidden(true).animation(nil, value: p)
            HStack(alignment: .lastTextBaseline, spacing: 20) {
                Text("\(Int(p * 100))%").font(.system(size: 64, weight: .bold).width(.expanded)).monospacedDigit()
                    .contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.stage.title).font(.system(size: 20, weight: .semibold))
                    Text(m.detail.isEmpty ? " " : m.detail).font(.system(size: 13)).foregroundStyle(Ink.dim).lineLimit(
                        1
                    ).truncationMode(.middle)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    Text(timecode(max(0, t.date.timeIntervalSince(m.began)))).font(.system(size: 15, weight: .medium))
                        .monospacedDigit().foregroundStyle(Ink.dim).accessibilityLabel("Time so far")
                }
                Button("Cancel") { m.cancel() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                ForEach(m.plan, id: \.self) { s in
                    let v = s.rawValue < m.stage.rawValue ? 1 : s == m.stage ? m.part : 0
                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Ink.raised)
                                Capsule().fill(Ink.hot).frame(width: g.size.width * v)
                            }
                        }.frame(height: 6)
                        Text(s.title).font(.system(size: 11.5, weight: s == m.stage ? .semibold : .regular))
                            .foregroundStyle(s.rawValue <= m.stage.rawValue ? Ink.text : Ink.dim).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel("Progress").accessibilityValue(
                "\(Int(p * 100)) percent, \(m.stage.title)")
        }.padding(EdgeInsets(top: 48, leading: 36, bottom: 32, trailing: 36)).animation(
            .smooth(duration: 0.4), value: p)
    }
}

/// SwiftUI's own VideoPlayer crashes when an app is built outside Xcode, so this wraps the AppKit one.
struct Player: NSViewRepresentable {
    let player: AVPlayer?
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.videoGravity = .resizeAspect
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

struct DoneView: View {
    @EnvironmentObject var m: AppModel
    @State private var film = 0
    @State private var player: AVPlayer?
    @State private var copied = ""
    var body: some View {
        if let o = m.output {
            HStack(spacing: 0) {
                VStack(spacing: 14) {
                    if !o.films.isEmpty {
                        Player(player: player).clipShape(.rect(cornerRadius: 14))
                        if o.films.count > 1 {
                            Picker("Version", selection: $film) {
                                ForEach(o.films.indices, id: \.self) {
                                    Text(o.films[$0].lastPathComponent.contains("16x9") ? "Landscape" : "Vertical").tag(
                                        $0)
                                }
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                        }
                    } else {
                        Color.black.overlay { Pic(cg: m.live, fill: false) }.clipShape(.rect(cornerRadius: 14))
                    }
                }.padding(EdgeInsets(top: 48, leading: 32, bottom: 28, trailing: 28))
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(o.films.isEmpty ? "Your files are ready" : "Your video is ready").font(
                            .system(size: 26, weight: .bold).width(.expanded)
                        ).fixedSize(horizontal: false, vertical: true)
                        Text("Saved in output/\(o.folder.lastPathComponent)").font(.system(size: 13)).foregroundStyle(
                            Ink.dim)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(o.films, id: \.self) { f in
                            row("film", f.lastPathComponent.contains("16x9") ? "Landscape video" : "Vertical video", f)
                        }
                        if o.clips > 0 {
                            row("tag", "\(o.clips) named clips", o.folder.appendingPathComponent("clips"))
                        }
                        if !o.docs.isEmpty, !o.films.isEmpty {
                            row("photo", "Thumbnails", o.folder.appendingPathComponent("thumbnails"))
                        }
                        ForEach(o.docs, id: \.self) { d in row("text.document", d.lastPathComponent, d) }
                    }
                    if let t = o.titles.first, m.opts.youtube {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Suggested title").font(.system(size: 12)).foregroundStyle(Ink.dim)
                            Text(t).font(.system(size: 15, weight: .semibold)).textSelection(.enabled).fixedSize(
                                horizontal: false, vertical: true)
                            HStack {
                                copy("Copy Title", t)
                                copy("Copy Description", o.body)
                            }
                        }
                    }
                    ForEach(o.warnings, id: \.self) {
                        Label($0, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(
                            Ink.hot)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 12) {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([o.films.first ?? o.folder])
                        }.buttonStyle(BigButton()).keyboardShortcut(.defaultAction)
                        HStack {
                            if !o.films.isEmpty, m.board != nil {
                                Button("Change Shots") {
                                    player?.pause()
                                    m.reopen()
                                }.buttonStyle(QuietButton())
                            }
                            Button("Make Another") {
                                player?.pause()
                                withAnimation { m.screen = .setup }
                            }.buttonStyle(QuietButton())
                        }
                    }
                }.padding(EdgeInsets(top: 52, leading: 26, bottom: 28, trailing: 26)).frame(width: 372).frame(
                    maxHeight: .infinity, alignment: .top
                ).background(Ink.panel)
            }
            .onAppear { load(o) }.onChange(of: film) { load(o) }.onDisappear { player?.pause() }
        }
    }
    private func load(_ o: Output) {
        player?.pause()
        if o.films.indices.contains(film) { player = AVPlayer(url: o.films[film]) }
    }
    private func row(_ i: String, _ t: String, _ u: URL) -> some View {
        Button {
            NSWorkspace.shared.open(u)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: i).foregroundStyle(Ink.hot).frame(width: 20)
                Text(t).lineLimit(1)
                Spacer()
                Image(systemName: "arrow.up.forward").font(.system(size: 11)).foregroundStyle(Ink.dim)
            }
            .font(.system(size: 13)).padding(.vertical, 9).contentShape(.rect).overlay(alignment: .bottom) {
                Ink.line.frame(height: 1)
            }
        }.buttonStyle(.plain).accessibilityHint("Opens it")
    }
    private func copy(_ l: String, _ t: String) -> some View {
        Button(copied == l ? "Copied" : l) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t, forType: .string)
            copied = l
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if copied == l { copied = "" }
            }
        }.buttonStyle(QuietButton())
    }
}
