import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// The opening title and the end card. They lie over the film, so neither its length nor its music changes.
/// The preview and the finished video both use this.
final class Titles: @unchecked Sendable {
    private let title: CIImage?, card: CIImage?, frame: CGRect
    private let from = 0.35, to: Double, end: Double, last: Double

    /// Nothing to show means there is nothing to do.
    init?(_ s: Settings, end: Double, width: Int, height: Int) {
        let size = CGSize(width: width, height: height)
        let face = Face(s.template)
        title = s.title.trimmed.isEmpty ? nil : Self.draw(size, Self.opening(s, face, size), low: true)
        let rows = s.ending ? Self.ending(s, face, size) : []
        card = rows.isEmpty ? nil : Self.draw(size, rows, low: false)
        guard title != nil || card != nil else { return nil }
        frame = CGRect(origin: .zero, size: size)
        self.end = end
        to = min(3.8, end * 0.4)
        last = min(3.1, end * 0.4)
    }

    /// The finished picture `t` seconds into the film with whatever belongs over it.
    func over(_ picture: CIImage, at t: Double) -> CIImage {
        func ease(_ x: Double) -> Double {
            let u = clamp(x, 0, 1)
            return u * u * (3 - 2 * u)
        }
        if let card, t > end - last {
            let on = ease((t - end + last) / 0.7)
            let off = ease((end - t) / 0.55)
            let h = frame.height
            let calm = Self.dim(picture.clampedToExtent().applyingGaussianBlur(sigma: h * 0.016 * on), 1 - 0.62 * on)
                .cropped(to: frame)
            return lay(
                card, on: calm, light: min(ease((t - end + last - 0.25) / 0.7), off),
                grow: 0.985 + 0.02 * (t - end + last) / last)
        }
        if let title, t > from, t < to {
            let light = min(ease((t - from) / 0.7), ease((to - t) / 0.6))
            return lay(
                title, on: Self.dim(picture, 1 - 0.12 * light).cropped(to: frame), light: light,
                grow: 1 + 0.035 * (t - from) / (to - from))
        }
        return picture
    }
    private func lay(_ i: CIImage, on back: CIImage, light: Double, grow k: Double) -> CIImage {
        let c = CGPoint(x: frame.midX, y: frame.midY)
        let m = CIFilter.colorMatrix()
        m.inputImage = i.transformed(
            by: CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: k, y: k).translatedBy(x: -c.x, y: -c.y))
        m.rVector = CIVector(x: light, y: 0, z: 0, w: 0)
        m.gVector = CIVector(x: 0, y: light, z: 0, w: 0)
        m.bVector = CIVector(x: 0, y: 0, z: light, w: 0)
        m.aVector = CIVector(x: 0, y: 0, z: 0, w: light)
        return m.outputImage!.composited(over: back).cropped(to: frame)
    }
    private static func dim(_ i: CIImage, _ k: Double) -> CIImage {
        let m = CIFilter.colorMatrix()
        m.inputImage = i
        m.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
        m.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        m.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
        return m.outputImage!
    }

    // MARK: Drawing

    /// The lettering that goes with an editing style.
    private struct Face {
        let t: Template
        init(_ t: Template) { self.t = t }
        var shouts: Bool { t == .epic || t == .fast }
        func font(_ size: Double, strong: Bool) -> NSFont {
            switch t {
            case .epic: return .systemFont(ofSize: size, weight: strong ? .heavy : .medium, width: .expanded)
            case .fast: return .systemFont(ofSize: size, weight: strong ? .black : .semibold, width: .condensed)
            case .vlog:
                let f = NSFont.systemFont(ofSize: size, weight: strong ? .bold : .medium)
                return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
            default:
                let f = NSFont.systemFont(ofSize: size, weight: strong ? .medium : .regular)
                return f.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? f
            }
        }
        func text(_ s: String, _ size: Double, strong: Bool) -> NSAttributedString {
            // Arabic letters are joined, so they can't be spaced out.
            let joined = s.unicodeScalars.contains {
                (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFF).contains($0.value)
            }
            let space =
                joined
                ? 0 : t == .epic ? (strong ? 0.07 : 0.16) : t == .fast ? (strong ? 0.01 : 0.08) : strong ? 0.005 : 0.03
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.lineBreakMode = .byWordWrapping
            p.lineHeightMultiple = joined ? 1 : 0.96
            return NSAttributedString(
                string: shouts ? s.uppercased() : s,
                attributes: [
                    .font: font(size, strong: strong), .kern: size * space, .foregroundColor: NSColor.white,
                    .paragraphStyle: p,
                ])
        }
        /// As large as fits in this width, on at most so many lines, without breaking a word.
        func fit(_ s: String, _ most: Double, _ width: Double, lines: Int, strong: Bool) -> NSAttributedString {
            var size = most
            while size > most * 0.2 {
                let t = text(s, size, strong: strong)
                let word =
                    s.split(whereSeparator: \.isWhitespace).map { text(String($0), size, strong: strong).size().width }
                    .max() ?? 0
                if word <= width,
                    t.boundingRect(
                        with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]
                    ).height <= t.size().height * (Double(lines) + 0.2)
                {
                    return t
                }
                size *= 0.95
            }
            return text(s, size, strong: strong)
        }
    }
    private enum Row {
        case words(NSAttributedString)
        case rule(Double)
        case logo(CGImage, CGSize)
        case gap(Double)
    }

    private static func opening(_ s: Settings, _ f: Face, _ z: CGSize) -> [Row] {
        let tall = z.height > z.width
        let u = tall ? z.width : z.height
        let w = z.width * (tall ? 0.86 : 0.8)
        let big = f.fit(s.title.trimmed, u * (tall ? 0.13 : 0.135), w, lines: tall ? 3 : 2, strong: true)
        guard !s.name.trimmed.isEmpty else { return [.words(big)] }
        return [
            .words(big), .gap(u * 0.03), .rule(u * 0.12), .gap(u * 0.032),
            .words(f.fit(s.name.trimmed, u * (tall ? 0.042 : 0.036), w, lines: 1, strong: false)),
        ]
    }
    private static func ending(_ s: Settings, _ f: Face, _ z: CGSize) -> [Row] {
        let tall = z.height > z.width
        let u = tall ? z.width : z.height
        let w = z.width * (tall ? 0.86 : 0.7)
        var out: [Row] = []
        if let l = s.logo.flatMap(Logo.read) {
            let k = min(u * (tall ? 0.42 : 0.34) / Double(l.height), z.width * (tall ? 0.6 : 0.4) / Double(l.width))
            out.append(.logo(l, CGSize(width: Double(l.width) * k, height: Double(l.height) * k)))
        }
        if !s.name.trimmed.isEmpty {
            if !out.isEmpty { out.append(.gap(u * 0.05)) }
            out.append(.words(f.fit(s.name.trimmed, u * (tall ? 0.085 : 0.075), w, lines: 2, strong: true)))
        }
        if !s.line.trimmed.isEmpty {
            if !out.isEmpty { out.append(.gap(u * 0.026)) }
            out.append(.words(f.fit(s.line.trimmed, u * (tall ? 0.044 : 0.036), w, lines: 2, strong: false)))
        }
        return out
    }
    /// One row under the other, in the middle of the picture.
    private static func draw(_ z: CGSize, _ rows: [Row], low: Bool) -> CIImage? {
        let w = z.width * 0.9
        func size(_ r: Row) -> CGSize {
            switch r {
            case .words(let t):
                let b = t.boundingRect(
                    with: CGSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
                return CGSize(width: w, height: b.height.rounded(.up))
            case .rule(let l): return CGSize(width: l, height: max(1.5, z.height * 0.0022))
            case .logo(_, let s): return s
            case .gap(let g): return CGSize(width: 0, height: g)
            }
        }
        guard
            let c = CGContext(
                data: nil, width: Int(z.width), height: Int(z.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let was = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.current = was }
        // An opening title keeps off faces: it stands in the lower third, on a shade that runs out towards the top.
        let tall = z.height > z.width
        let all = rows.map { size($0).height }.reduce(0, +)
        let middle = low ? max(z.height * (tall ? 0.3 : 0.24), all / 2 + z.height * (tall ? 0.16 : 0.07)) : z.height / 2
        if low,
            let g = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                colors: (0...12).map { k in
                    let u = 1 - Double(k) / 12
                    return CGColor(gray: 0, alpha: 0.62 * u * u * (3 - 2 * u))
                } as CFArray, locations: nil)
        {
            // Past the edges too, as the title grows a little while it is there.
            c.drawLinearGradient(
                g, start: .zero, end: CGPoint(x: 0, y: min(z.height, middle + all / 2 + z.height * 0.34)),
                options: [.drawsBeforeStartLocation])
        }
        c.interpolationQuality = .high
        c.setShadow(offset: .zero, blur: min(z.width, z.height) * 0.02, color: CGColor(gray: 0, alpha: 0.45))
        var y = middle + all / 2
        for r in rows {
            let s = size(r)
            y -= s.height
            let box = CGRect(x: (z.width - s.width) / 2, y: y, width: s.width, height: s.height)
            switch r {
            case .words(let t): t.draw(with: even(t, box), options: [.usesLineFragmentOrigin])
            case .rule:
                c.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0.22, alpha: 1))
                c.fill(box)
            case .logo(let l, _):
                c.saveGState()
                // A photo of a logo is a square; its corners are rounded so that it looks meant.
                if !Logo.clear(l) {
                    c.addPath(
                        CGPath(
                            roundedRect: box, cornerWidth: s.height * 0.08, cornerHeight: s.height * 0.08,
                            transform: nil))
                    c.clip()
                }
                c.draw(l, in: box)
                c.restoreGState()
            case .gap: break
            }
        }
        return c.makeImage().map { CIImage(cgImage: $0) }
    }
    /// As narrow as it can be on the same number of lines, so that the lines are about equally long.
    private static func even(_ t: NSAttributedString, _ box: CGRect) -> CGRect {
        func height(_ w: Double) -> Double {
            t.boundingRect(with: CGSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
                .height
        }
        let h = height(box.width)
        guard h > t.size().height * 1.5 else { return box }
        let word =
            t.string.split(whereSeparator: \.isWhitespace).map { w in
                NSAttributedString(string: String(w), attributes: t.attributes(at: 0, effectiveRange: nil)).size().width
            }.max() ?? 0
        var lo = min(word, box.width)
        var hi = box.width
        for _ in 0..<14 {
            let m = (lo + hi) / 2
            if height(m) <= h + 0.5 { hi = m } else { lo = m }
        }
        let w = min(box.width, hi + 1)
        return CGRect(x: box.midX - w / 2, y: box.minY, width: w, height: box.height)
    }
}

extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }

/// The user's logo. Arrowcut keeps its own copy, so the file it came from can go.
enum Logo {
    static func read(_ u: URL) -> CGImage? {
        CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
    /// Any picture as a PNG of a sensible size, without empty edges.
    static func png(_ u: URL) -> Data? {
        guard let im = NSImage(contentsOf: u), im.size.width > 0, im.size.height > 0 else { return nil }
        let px = im.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
        let k = (px > 0 ? min(1400, Double(px)) : 1400) / max(im.size.width, im.size.height)
        let w = max(1, Int(im.size.width * k))
        let h = max(1, Int(im.size.height * k))
        guard
            let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        im.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let all = c.makeImage() else { return nil }
        let out = edges(c, w, h).flatMap { all.cropping(to: $0) } ?? all
        let d = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, out, nil)
        return CGImageDestinationFinalize(to) ? d as Data : nil
    }
    /// The part that isn't see-through, with the origin at the top left.
    private static func edges(_ c: CGContext, _ w: Int, _ h: Int) -> CGRect? {
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = c.bytesPerRow
        var x0 = w
        var x1 = -1
        var y0 = h
        var y1 = -1
        for y in 0..<h {
            for x in 0..<w where p[y * row + x * 4 + 3] > 8 {
                x0 = min(x0, x)
                x1 = max(x1, x)
                y0 = min(y0, y)
                y1 = max(y1, y)
            }
        }
        return x1 >= x0 && y1 >= y0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }
    /// Whether some of it is see-through.
    static func clear(_ l: CGImage) -> Bool {
        let n = 32
        var v = [UInt8](repeating: 0, count: n * n * 4)
        CGContext(
            data: &v, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(l, in: CGRect(x: 0, y: 0, width: n, height: n))
        return stride(from: 3, to: v.count, by: 4).filter { v[$0] < 200 }.count > n * n / 50
    }
}
