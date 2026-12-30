import SwiftUI

// MARK: Start

struct StartView: View {
    @EnvironmentObject var m: AppModel
    @State private var over = false
    var body: some View {
        VStack(spacing: 26) {
            Spacer()
            if m.screen == .scanning {
                ProgressView().controlSize(.large)
                Text(m.opening).font(.system(size: 22, weight: .semibold))
            } else {
                Mark().frame(width: 92, height: 92)
                VStack(spacing: 10) {
                    Text("Drop your raw footage here").font(.system(size: 38, weight: .bold).width(.expanded))
                    Text(
                        "Arrowcut watches every clip, picks the best moments, colors them and cuts a finished video.\nEverything stays on this Mac."
                    ).font(.system(size: 15)).foregroundStyle(Ink.dim).multilineTextAlignment(.center).lineSpacing(4)
                }
                Button("Choose Folder") { m.choose() }.buttonStyle(BigButton()).keyboardShortcut(.defaultAction)
                if let e = m.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Ink.hot).font(
                        .system(size: 13))
                }
            }
            Spacer()
            if m.screen == .start, !m.recent.isEmpty { Recents() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(
                over ? Ink.hot : Ink.line, style: StrokeStyle(lineWidth: over ? 3 : 1.5, dash: over ? [] : [9, 7])
            ).padding(EdgeInsets(top: 40, leading: 24, bottom: 24, trailing: 24)).allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { u, _ in
            guard let f = u.first, m.screen == .start else { return false }
            m.open(f)
            return true
        } isTargeted: {
            over = $0
        }
        .overlay(alignment: .topTrailing) {
            if m.screen == .start {
                Button {
                    m.about = true
                } label: {
                    Label("About", systemImage: "info.circle")
                }.buttonStyle(QuietButton()).help("Who made Arrowcut").padding(.top, 58).padding(.trailing, 42)
            }
        }
        .animation(.easeOut(duration: 0.15), value: over)
    }
}

/// The storyboards of earlier days, the last one first.
struct Recents: View {
    @EnvironmentObject var m: AppModel
    @State private var ask: AppModel.Recent?
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
    static func about(_ f: Project.Film) -> String { "\(f.shots) shots, \(timecode(f.seconds)), \(f.s.template.name)" }
    var body: some View {
        VStack(spacing: 14) {
            Text("Continue where you stopped").font(.system(size: 14, weight: .semibold))
            ScrollView(.horizontal) {
                HStack(spacing: 14) { ForEach(m.recent) { card($0) } }.padding(.horizontal, 2).frame(
                    minWidth: 0, maxWidth: .infinity)
            }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).fixedSize(
                horizontal: m.recent.count < 4, vertical: true)
        }.padding(.horizontal, 60).padding(.bottom, 52)
            .alert(
                "Forget this storyboard?",
                isPresented: Binding {
                    ask != nil
                } set: {
                    if !$0 { ask = nil }
                }, presenting: ask
            ) { r in
                Button("Forget", role: .destructive) { m.forget(r) }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                Text(
                    "The shots you arranged for “\(r.p.name)” will be gone. Your footage and the videos you made stay where they are."
                )
            }
    }
    @ViewBuilder private func card(_ r: AppModel.Recent) -> some View {
        if let f = r.p.last {
            Button {
                m.resume(r)
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    Color.clear.frame(width: 224, height: 126).overlay { Pic(cg: r.picture) }.overlay {
                        if !r.here { Ink.bg.opacity(0.6) }
                    }.clipShape(.rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.p.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(
                            1)
                        Text(Self.about(f)).monospacedDigit().lineLimit(1)
                        Text(r.here ? Self.day.string(from: f.used) : "The folder can't be found").lineLimit(1)
                    }.font(.system(size: 12)).foregroundStyle(Ink.dim)
                }.frame(width: 224, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain).help(r.p.path).accessibilityLabel("Continue \(r.p.name), \(Self.about(f))")
                .contextMenu {
                    if r.here {
                        Button("Show in Finder") {
                            if let u = Store.find(r.p) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                        }
                    }
                    Button("Forget This Storyboard…") { ask = r }
                }
        }
    }
}
