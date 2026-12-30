import AVKit
import SwiftUI

/// Asks before quitting halfway, and clears half-made files on the way out.
final class Quit: NSObject, NSApplicationDelegate {
    @MainActor static weak var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool {
        Quit.model.map { $0.screen != .working && !$0.unsaved } ?? true
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard let m = Quit.model else { return .terminateNow }
        m.keep()
        guard m.screen == .working || m.unsaved else { return .terminateNow }
        let busy = m.screen == .working
        let q = NSAlert()
        q.messageText = busy ? "Stop making this video?" : "Quit without making this video?"
        q.informativeText =
            busy
            ? "It isn't finished. Your storyboard is saved and your original footage is safe."
            : "The shots you changed couldn't be saved and will be forgotten. Your original footage is safe."
        q.addButton(withTitle: busy ? "Keep Going" : "Keep Editing")
        q.addButton(withTitle: busy ? "Stop and Quit" : "Quit")
        guard q.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task { @MainActor in
            await m.stop()
            a.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct ArrowcutApp: App {
    @NSApplicationDelegateAdaptor(Quit.self) private var quit
    @StateObject private var m = AppModel()
    var body: some Scene {
        Window("Arrowcut", id: "main") {
            Root().environmentObject(m).ignoresSafeArea().frame(minWidth: 1080, minHeight: 720).background(Ink.bg)
                .foregroundStyle(Ink.text).preferredColorScheme(.dark).tint(Ink.hot)
                .onAppear {
                    let a = CommandLine.arguments
                    Quit.model = m
                    // A test must not take over the Mac while somebody works on it.
                    if a.contains("--snap") {
                        NSApp.setActivationPolicy(.accessory)
                    } else {
                        NSApp.setActivationPolicy(.regular)
                        NSApp.activate()
                    }
                    if let i = a.firstIndex(of: "--snap"), a.count > i + 1 {
                        Snap.run(m, to: URL(fileURLWithPath: a[i + 1]))
                    }
                    if let i = a.firstIndex(of: "--open"), a.count > i + 1 {
                        m.open(URL(fileURLWithPath: a[i + 1], isDirectory: true))
                    }
                }
        }
        .windowStyle(.hiddenTitleBar).defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(replacing: .appInfo) { Button("About Arrowcut") { m.about = true } }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { m.choose() }.keyboardShortcut("o").disabled(m.screen == .working)
                Menu("Open Recent") { ForEach(m.recent) { r in Button(r.p.name) { m.resume(r) }.disabled(!r.here) } }
                    .disabled(m.recent.isEmpty || m.screen == .working)
            }
            // The storyboard has its own steps to undo; everywhere else this is the usual text undo.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    if m.screen == .board {
                        m.board?.undo()
                    } else {
                        NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                    }
                }.keyboardShortcut("z")
                Button("Redo") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }.keyboardShortcut(
                    "z", modifiers: [.command, .shift]
                ).disabled(m.screen == .board)
            }
        }
    }
}

extension Quit {
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Quit.model?.close() } }
    /// Clears temporary sound files a crash may have left behind.
    func applicationDidFinishLaunching(_ n: Notification) {
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-86400)
        for u
            in (try? fm.contentsOfDirectory(
                at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where u.lastPathComponent.hasPrefix("arrowcut-") && u.pathExtension == "caf" {
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < old {
                try? fm.removeItem(at: u)
            }
        }
    }
}

struct Root: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        Group {
            switch m.screen {
            case .start, .scanning: StartView()
            case .setup: SetupView()
            case .working: WorkView()
            case .board: if let b = m.board { BoardView(b: b) }
            case .done: DoneView()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).sheet(isPresented: $m.about) { AboutView() }
    }
}

// MARK: Parts
