import SwiftUI

enum Ink {
    static let bg = Color(red: 0.063, green: 0.067, blue: 0.075), panel = Color(red: 0.098, green: 0.104, blue: 0.116),
        raised = Color(red: 0.145, green: 0.153, blue: 0.169)
    static let line = Color.white.opacity(0.09), text = Color(red: 0.95, green: 0.945, blue: 0.93),
        dim = Color(red: 0.66, green: 0.665, blue: 0.68)
    static let hot = Color(red: 1.0, green: 0.50, blue: 0.22)
}

struct BigButton: ButtonStyle {
    @Environment(\.isEnabled) var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 15, weight: .semibold)).padding(.horizontal, 26).frame(height: 44)
            .foregroundStyle(Color.black.opacity(0.88)).background(
                Ink.hot.opacity(on ? (c.isPressed ? 0.8 : 1) : 0.35), in: .capsule
            ).contentShape(.capsule)
    }
}
struct QuietButton: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .medium)).padding(.horizontal, 14).frame(height: 32)
            .background(Ink.raised.opacity(c.isPressed ? 0.6 : 1), in: .capsule).contentShape(.capsule)
    }
}
struct Pic: View {
    let cg: CGImage?
    var fill = true
    var body: some View {
        if let cg {
            Image(decorative: cg, scale: 1).resizable().interpolation(.high).aspectRatio(
                contentMode: fill ? .fill : .fit)
        } else {
            Ink.raised
        }
    }
}
struct Section<C: View>: View {
    let title: String
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 14, weight: .semibold))
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The app mark: an arrowhead that is also a play button.
struct Mark: View {
    var body: some View {
        Canvas { c, s in
            let w = s.width
            let h = s.height
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            var head = Path()
            head.move(to: p(0.42, 0.14))
            head.addLine(to: p(0.98, 0.5))
            head.addLine(to: p(0.42, 0.86))
            head.addLine(to: p(0.54, 0.5))
            head.closeSubpath()
            c.fill(head, with: .color(Ink.hot))
            for y in [0.36, 0.5, 0.64] {
                var l = Path()
                l.move(to: p(y == 0.5 ? 0.02 : 0.14, y))
                l.addLine(to: p(y == 0.5 ? 0.42 : 0.36, y))
                c.stroke(l, with: .color(Ink.text), style: StrokeStyle(lineWidth: h * 0.055, lineCap: .round))
            }
        }.accessibilityHidden(true)
    }
}
