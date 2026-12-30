// Draws the app icon: swift tools/icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (n, px) in [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
    ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
] {
    let r = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = Double(px)
    func p(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: x * s, y: (1 - y) * s) }
    let tile = NSBezierPath(
        roundedRect: NSRect(x: 0.1 * s, y: 0.1 * s, width: 0.8 * s, height: 0.8 * s), xRadius: 0.18 * s,
        yRadius: 0.18 * s)
    NSGradient(
        starting: NSColor(red: 0.17, green: 0.18, blue: 0.2, alpha: 1),
        ending: NSColor(red: 0.06, green: 0.065, blue: 0.075, alpha: 1))!.draw(in: tile, angle: -90)
    let h = NSBezierPath()
    h.move(to: p(0.47, 0.27))
    h.line(to: p(0.8, 0.5))
    h.line(to: p(0.47, 0.73))
    h.line(to: p(0.54, 0.5))
    h.close()
    NSColor(red: 1, green: 0.5, blue: 0.22, alpha: 1).setFill()
    h.fill()
    NSColor(red: 0.95, green: 0.945, blue: 0.93, alpha: 1).setStroke()
    for (y, a, b) in [(0.42, 0.29, 0.44), (0.5, 0.21, 0.47), (0.58, 0.29, 0.44)] {
        let l = NSBezierPath()
        l.lineWidth = 0.034 * s
        l.lineCapStyle = .round
        l.move(to: p(a, y))
        l.line(to: p(b, y))
        l.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    try! r.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon_\(n).png"))
}
