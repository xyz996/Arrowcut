import SwiftUI

/// Who made the app, what is in it, and how to reach the maker.
struct AboutView: View {
    static let maker = "Abdulrahman Gharaibeh"
    /// A phone number to show, from `Resources/contact.txt`. That file isn't in the repository: it is only for your own builds.
    static let phone: String? = Bundle.main.url(forResource: "contact", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8).trimmed }.flatMap { $0.isEmpty ? nil : $0 }
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    var body: some View {
        VStack(spacing: 0) {
            Mark().frame(width: 76, height: 76).padding(.top, 38)
            Text("Arrowcut").font(.system(size: 28, weight: .bold).width(.expanded)).padding(.top, 16)
            Text("Version \(Self.version)").font(.system(size: 13)).foregroundStyle(Ink.dim).monospacedDigit().padding(
                .top, 4)

            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    Text("Made with")
                    Image(systemName: "heart.fill").foregroundStyle(Ink.hot).accessibilityLabel("love")
                    Text("by")
                }.font(.system(size: 13)).foregroundStyle(Ink.dim).accessibilityElement(children: .combine)
                Text(Self.maker).font(.system(size: 19, weight: .semibold))
                if let phone = Self.phone {
                    Button {
                        copy(phone)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: copied ? "checkmark" : "phone.fill").font(.system(size: 11))
                            Text(copied ? "Number copied" : phone).monospacedDigit()
                        }.frame(width: 172)
                    }.buttonStyle(QuietButton()).help("Copy the number").accessibilityLabel(
                        "Copy the phone number \(phone)"
                    ).padding(.top, 7)
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 20).background(Ink.panel, in: .rect(cornerRadius: 14))
                .padding(.top, 24)

            VStack(alignment: .leading, spacing: 11) {
                fact("wifi.slash", "Works without internet. Your footage never leaves this Mac.")
                fact("lock.fill", "Your original clips are only read, never changed.")
                fact("music.note", "Music by Kevin MacLeod (incompetech.com), licensed under CC BY 4.0.")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 22)

            Button("Done") { dismiss() }.buttonStyle(BigButton()).keyboardShortcut(.defaultAction).padding(.top, 26)
                .padding(.bottom, 30)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).frame(width: 0, height: 0).opacity(0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 34).frame(width: 420).background(Ink.bg).foregroundStyle(Ink.text).preferredColorScheme(
            .dark
        ).tint(Ink.hot)
    }
    private func fact(_ i: String, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: i).font(.system(size: 12)).foregroundStyle(Ink.hot).frame(width: 18)
            Text(t).font(.system(size: 13)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func copy(_ phone: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(phone.filter { $0.isNumber || $0 == "+" }, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }
}
