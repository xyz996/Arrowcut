import AVFoundation
import CoreGraphics

/// Paints a folder of short clips, so that anybody can try the app, and test it, without footage of their own.
/// Everything is drawn here: an arrow in flight, dunes, balloons, the sea, birds and snow.
enum Demo {
    /// A picture 16 wide and 9 high, with the origin at the lower left, at a moment of the clip.
    typealias Scene = @Sendable (CGContext, Double) -> Void

    static let scenes: [(name: String, draw: Scene)] = [
        ("Arrow", arrow), ("Balloons", balloons), ("Birds", birds), ("Dunes", dunes), ("Sea", sea), ("Snow", snow),
        ("Target", target),
    ]

    @discardableResult
    static func make(in dir: URL, width: Int = 1920, seconds: Double = 9) async throws -> [URL] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try await withThrowingTaskGroup(of: URL.self) { g in
            for (i, s) in scenes.enumerated() {
                g.addTask {
                    let u = dir.appendingPathComponent(s.name + ".mov")
                    try? FileManager.default.removeItem(at: u)
                    try await write(s.draw, to: u, width: width, seconds: seconds, seed: UInt64(i + 1))
                    return u
                }
            }
            return try await g.reduce(into: []) { $0.append($1) }.sorted { $0.path < $1.path }
        }
    }

    // MARK: Scenes

    private static let arrow: Scene = { c, t in
        sky(c, (0.16, 0.38, 0.66), (0.98, 0.72, 0.46))
        sun(c, 12.4, 3.1, 0.75, (1, 0.93, 0.78))
        ridge(c, 2.7, 0.9, 0.5, t * 0.5, (0.72, 0.50, 0.42))
        ridge(c, 1.9, 0.7, 0.8, t * 1.2 + 9, (0.47, 0.30, 0.28))
        // The camera flies along; the arrow wavers a little and slowly gains on it.
        let x = 4.2 + t * 0.55
        let y = 5.2 + sin(t * 1.3) * 0.35
        shaft(c, x, y, 5.2, cos(t * 1.3) * 0.05 + sin(t * 24) * 0.006)
        for k in 0..<7 {
            let far = (Double(k) * 3.1 - t * 9).truncatingRemainder(dividingBy: 22)
            line(c, far < 0 ? far + 22 : far, 1.2 + Double(k % 4) * 2, 1.6, 0.02, (1, 1, 1), 0.25)
        }
        ridge(c, 0.7, 0.4, 1.5, t * 5, (0.20, 0.13, 0.14))
    }

    private static let target: Scene = { c, t in
        sky(c, (0.35, 0.62, 0.86), (0.94, 0.92, 0.80))
        ridge(c, 3.4, 0.7, 0.4, 3 + t * 0.05, (0.62, 0.72, 0.58))
        ridge(c, 2.3, 0.4, 0.7, 7 + t * 0.09, (0.44, 0.58, 0.36))
        let hit = 4.2
        let x = 10.6
        let y = 4.6
        let shake = t > hit ? exp(-(t - hit) * 5) * sin((t - hit) * 45) * 0.12 : 0
        for leg in [-1.5, 1.5] { line(c, x + leg - 0.09, 0.9, 0.18, 3.2, (0.42, 0.28, 0.17), 1) }
        let rings: [(Double, (Double, Double, Double))] = [
            (2.3, (0.96, 0.95, 0.91)), (1.85, (0.15, 0.16, 0.19)), (1.4, (0.22, 0.52, 0.78)),
            (0.95, (0.86, 0.25, 0.22)), (0.5, (0.98, 0.80, 0.28)),
        ]
        for (r, color) in rings { disc(c, x + shake, y, r, color) }
        let at = t < hit ? -5 + (t / hit) * 1.2 : x + shake - 3.45  // the point is in the gold
        let fly = t > hit - 0.35 && t < hit ? -5 + (t - hit + 0.35) / 0.35 * (x + 1.55) : at
        shaft(c, fly, y + (t < hit ? 0.25 * (hit - t) / hit : 0), 3, t > hit ? shake * 0.4 : 0)
        ridge(c, 0.9, 0.25, 1.6, 1, (0.27, 0.40, 0.22))
    }

    private static let dunes: Scene = { c, t in
        sky(c, (0.24, 0.20, 0.42), (0.99, 0.58, 0.36))
        sun(c, 5.2 + t * 0.05, 4.4 - t * 0.06, 1.05, (1, 0.86, 0.56))
        ridge(c, 3.8, 0.8, 0.32, t * 0.35, (0.80, 0.42, 0.33))
        ridge(c, 2.8, 0.9, 0.42, t * 0.75 + 4, (0.64, 0.31, 0.28))
        ridge(c, 1.7, 0.8, 0.55, t * 1.3 + 11, (0.43, 0.20, 0.23))
        ridge(c, 0.6, 0.5, 0.8, t * 2.2 + 2, (0.22, 0.11, 0.16))
    }

    private static let balloons: Scene = { c, t in
        sky(c, (0.30, 0.56, 0.84), (0.99, 0.86, 0.72))
        ridge(c, 1.9, 0.9, 0.5, t * 0.2 + 5, (0.55, 0.62, 0.70))
        ridge(c, 1.0, 0.7, 0.8, t * 0.35, (0.32, 0.42, 0.48))
        let all: [(Double, Double, Double, (Double, Double, Double))] = [
            (3.0, 4.4, 0.8, (0.95, 0.62, 0.26)), (12.8, 5.0, 0.95, (0.26, 0.54, 0.62)),
            (7.6, 3.6, 1.7, (0.89, 0.30, 0.26)),
        ]
        for (k, b) in all.enumerated() {
            balloon(c, b.0 + sin(t * 0.5 + Double(k)) * 0.3, b.1 + t * 0.16 * b.2, b.2, b.3)
        }
    }

    private static let sea: Scene = { c, t in
        sky(c, (0.12, 0.30, 0.52), (0.98, 0.79, 0.58))
        sun(c, 8, 4.3, 0.9, (1, 0.90, 0.70))
        for k in 0..<7 {
            let d = Double(k) / 6
            wave(
                c, 4.1 - d * 3.9, 0.05 + d * 0.22, 3.2 - d * 2.1, t * (0.5 + d * 1.6) + d * 9,
                mix((0.62, 0.56, 0.56), (0.05, 0.20, 0.32), d))
            if k == 2 { boat(c, 3 + t * 0.7, 3.0 + sin(t * 1.6) * 0.07, sin(t * 1.6 + 1) * 0.04) }
        }
    }

    private static let birds: Scene = { c, t in
        sky(c, (0.52, 0.72, 0.84), (0.99, 0.93, 0.82))
        ridge(c, 2.9, 1.1, 0.45, t * 0.25, (0.66, 0.74, 0.72))
        ridge(c, 1.7, 0.9, 0.7, t * 0.5 + 6, (0.39, 0.52, 0.48))
        for k in 0..<9 {
            let side = Double((k + 1) / 2) * (k % 2 == 0 ? 1 : -1)
            bird(
                c, 2.5 + t * 1.15 - abs(side) * 0.75, 5.7 + side * 0.42 + sin(t + Double(k)) * 0.08,
                0.62, sin(t * 7 + Double(k) * 0.8))
        }
        ridge(c, 0.5, 0.5, 1.2, t * 1.1, (0.17, 0.26, 0.24))
    }

    private static let snow: Scene = { c, t in
        sky(c, (0.20, 0.32, 0.50), (0.80, 0.86, 0.92))
        for (x, h, w, d) in [(4.0, 6.6, 5.0, 0.0), (11.6, 7.4, 6.0, 0.35), (7.8, 5.2, 5.2, 0.7)] {
            peak(c, x - t * 0.06 * (1 + d), h, w, mix((0.52, 0.62, 0.74), (0.30, 0.40, 0.53), d))
        }
        ridge(c, 1.4, 0.6, 0.6, t * 0.4, (0.90, 0.93, 0.97))
        var r = Seed(5)
        for _ in 0..<170 {
            let x = Double.random(in: 0...16, using: &r)
            let y = Double.random(in: 0...9, using: &r)
            let v = Double.random(in: 0.5...1.4, using: &r)
            let fall = (y - t * v * 1.4).truncatingRemainder(dividingBy: 9)
            disc(c, x + sin(t * v + y) * 0.3, fall < 0 ? fall + 9 : fall, 0.025 + v * 0.03, (1, 1, 1))
        }
    }

    // MARK: Shapes

    private typealias RGB = (Double, Double, Double)
    private static let space = CGColorSpace(name: CGColorSpace.itur_709)!
    private static func color(_ c: RGB, _ a: Double = 1) -> CGColor {
        CGColor(colorSpace: space, components: [c.0, c.1, c.2, a])!
    }
    private static func mix(_ a: RGB, _ b: RGB, _ p: Double) -> RGB {
        (a.0 + (b.0 - a.0) * p, a.1 + (b.1 - a.1) * p, a.2 + (b.2 - a.2) * p)
    }
    private static func sky(_ c: CGContext, _ top: RGB, _ low: RGB) {
        let g = CGGradient(colorsSpace: space, colors: [color(low), color(top)] as CFArray, locations: [0.2, 1])!
        c.drawLinearGradient(
            g, start: .zero, end: CGPoint(x: 0, y: 9), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    private static func sun(_ c: CGContext, _ x: Double, _ y: Double, _ r: Double, _ k: RGB) {
        let g = CGGradient(colorsSpace: space, colors: [color(k, 0.6), color(k, 0)] as CFArray, locations: [0, 1])!
        let p = CGPoint(x: x, y: y)
        c.drawRadialGradient(g, startCenter: p, startRadius: r * 0.7, endCenter: p, endRadius: r * 4, options: [])
        disc(c, x, y, r, k)
    }
    private static func disc(_ c: CGContext, _ x: Double, _ y: Double, _ r: Double, _ k: RGB) {
        c.setFillColor(color(k))
        c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    private static func line(
        _ c: CGContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ k: RGB, _ a: Double
    ) {
        c.setFillColor(color(k, a))
        c.fill(CGRect(x: x, y: y, width: w, height: h))
    }
    private static func shape(_ c: CGContext, _ k: RGB, _ p: [(Double, Double)]) {
        c.setFillColor(color(k))
        c.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) })
        c.closePath()
        c.fillPath()
    }
    /// Everything below a line of hills, with a few bushes and stones that show how fast it passes.
    private static func ridge(_ c: CGContext, _ y: Double, _ h: Double, _ f: Double, _ shift: Double, _ k: RGB) {
        func top(_ x: Double) -> Double {
            y + h * (sin(x * f) * 0.6 + sin(x * f * 2.3 + 1) * 0.28 + sin(x * f * 5.1) * 0.08)
        }
        let xs = Array(stride(from: 0, through: 16.0, by: 0.08))
        shape(c, k, [(0, 0)] + xs.map { ($0, top($0 + shift)) } + [(16, 0)])
        for n in Int(shift / 0.9) - 1...Int((shift + 16) / 0.9) + 1 {
            var r = Seed(UInt64(bitPattern: Int64(n + 1000)) &* 31)
            let at = Double(n) * 0.9 + Double.random(in: 0...0.7, using: &r)
            let size = Double.random(in: 0.03...0.11, using: &r) * (0.6 + f)
            let deep = Double.random(in: 0...0.6, using: &r) * h
            c.setFillColor(color(mix(k, (0.05, 0.05, 0.06), 0.3)))
            c.fillEllipse(
                in: CGRect(x: at - shift - size, y: top(at) - deep - size * 0.4, width: size * 2.2, height: size))
        }
    }
    private static func wave(_ c: CGContext, _ y: Double, _ h: Double, _ long: Double, _ shift: Double, _ k: RGB) {
        let xs = Array(stride(from: 0, through: 16.0, by: 0.08))
        func top(_ x: Double) -> Double {
            y + h * (sin(x * 6.283 / long + shift) + 0.4 * sin(x * 9.1 / long - shift * 0.7))
        }
        shape(c, k, [(0, 0)] + xs.map { ($0, top($0)) } + [(16, 0)])
        c.setStrokeColor(color(mix(k, (1, 0.95, 0.88), 0.45)))
        c.setLineWidth(0.02 + h * 0.08)
        c.addLines(between: xs.map { CGPoint(x: $0, y: top($0)) })
        c.strokePath()
    }
    private static func peak(_ c: CGContext, _ x: Double, _ h: Double, _ w: Double, _ k: RGB) {
        shape(c, k, [(x - w, 0), (x, h), (x + w, 0)])
        shape(c, mix(k, (0.1, 0.14, 0.22), 0.3), [(x, h), (x + w, 0), (x + w * 0.2, 0), (x + w * 0.08, h * 0.55)])
        shape(
            c, (0.95, 0.97, 1),
            [
                (x, h), (x - w * 0.27, h * 0.73), (x - w * 0.13, h * 0.77), (x - w * 0.02, h * 0.66),
                (x + w * 0.1, h * 0.77), (x + w * 0.26, h * 0.74),
            ])
    }
    /// An arrow with its point at `x + long`, turned by an angle.
    private static func shaft(_ c: CGContext, _ x: Double, _ y: Double, _ long: Double, _ turn: Double) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.rotate(by: turn)
        line(c, 0, -0.045, long, 0.09, (0.93, 0.80, 0.58), 1)
        line(c, 0, -0.045, long, 0.03, (0.58, 0.40, 0.24), 1)
        let head: RGB = (0.20, 0.22, 0.26)
        shape(c, head, [(long - 0.12, 0.15), (long + 0.5, 0), (long - 0.12, -0.15)])
        for (side, k) in [(1.0, (1.0, 0.5, 0.22)), (-1.0, (0.86, 0.36, 0.16))] as [(Double, RGB)] {
            shape(c, k, [(0.08, 0.04 * side), (-0.18, 0.32 * side), (0.62, 0.3 * side), (1.05, 0.04 * side)])
        }
        c.restoreGState()
    }
    private static func bird(_ c: CGContext, _ x: Double, _ y: Double, _ s: Double, _ flap: Double) {
        c.setStrokeColor(color((0.13, 0.17, 0.20)))
        c.setLineWidth(0.075)
        c.setLineCap(.round)
        let tip = flap * 0.32 * s
        c.move(to: CGPoint(x: x - s * 0.7, y: y + tip))
        c.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x - s * 0.3, y: y + abs(tip) + 0.16))
        c.addQuadCurve(
            to: CGPoint(x: x + s * 0.7, y: y + tip), control: CGPoint(x: x + s * 0.3, y: y + abs(tip) + 0.16))
        c.strokePath()
    }
    private static func balloon(_ c: CGContext, _ x: Double, _ y: Double, _ s: Double, _ k: RGB) {
        let body = CGMutablePath()
        body.move(to: CGPoint(x: x - 0.22 * s, y: y - 1.25 * s))
        body.addCurve(
            to: CGPoint(x: x, y: y + s), control1: CGPoint(x: x - 1.35 * s, y: y - 0.2 * s),
            control2: CGPoint(x: x - 0.95 * s, y: y + s))
        body.addCurve(
            to: CGPoint(x: x + 0.22 * s, y: y - 1.25 * s), control1: CGPoint(x: x + 0.95 * s, y: y + s),
            control2: CGPoint(x: x + 1.35 * s, y: y - 0.2 * s))
        c.saveGState()
        c.addPath(body)
        c.clip()
        line(c, x - 2 * s, y - 2 * s, 4 * s, 4 * s, k, 1)
        for (off, a) in [(-0.62, 0.32), (0, 0.42), (0.62, 0.2)] {
            c.setFillColor(color((1, 0.96, 0.88), a))
            c.fillEllipse(in: CGRect(x: x + (off - 0.15) * s, y: y - 1.4 * s, width: 0.3 * s, height: 2.5 * s))
        }
        c.restoreGState()
        line(c, x - 0.17 * s, y - 1.72 * s, 0.34 * s, 0.26 * s, (0.36, 0.23, 0.15), 1)
        for side in [-0.16, 0.14] { line(c, x + side * s, y - 1.5 * s, 0.02 * s, 0.28 * s, (0.2, 0.15, 0.12), 1) }
    }
    private static func boat(_ c: CGContext, _ x: Double, _ y: Double, _ turn: Double) {
        c.saveGState()
        c.translateBy(x: x, y: y)
        c.rotate(by: turn)
        shape(c, (0.97, 0.95, 0.90), [(0.05, 0.3), (0.05, 2.4), (1.15, 0.35)])
        shape(c, (1, 0.5, 0.22), [(-0.07, 0.35), (-0.07, 2.0), (-0.8, 0.4)])
        shape(c, (0.28, 0.17, 0.13), [(-1.0, 0.25), (1.25, 0.25), (0.9, -0.2), (-0.7, -0.2)])
        c.restoreGState()
    }

    // MARK: Files

    private static func write(_ draw: Scene, to u: URL, width: Int, seconds: Double, seed: UInt64) async throws {
        let height = width * 9 / 16
        let fps = 30
        let w = try AVAssetWriter(outputURL: u, fileType: .mov)
        let v = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ])
        let a = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000,
            ])
        let into = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: v,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        w.add(v)
        w.add(a)
        guard w.startWriting() else { throw w.error ?? AppError("The demo clip can't be written.") }
        w.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        // Picture and sound are handed over side by side: the file takes some of one, then wants some of the other.
        nonisolated(unsafe) let (pictures, sound, file, paint) = (v, a, w, into)
        @Sendable func ready(_ x: AVAssetWriterInput) async throws {
            while !x.isReadyForMoreMediaData {
                guard file.status == .writing else { throw file.error ?? AppError("The demo clip can't be written.") }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        async let heard: Void = {
            var wind = Wind(seed)
            for i in 0..<Int((seconds * 10).rounded(.up)) {
                try await ready(sound)
                guard sound.append(try wind.blow(4800, at: i * 4800)) else { break }
            }
            sound.markAsFinished()
        }()
        for i in 0..<frames {
            try await ready(pictures)
            guard let pool = paint.pixelBufferPool else { throw AppError("The demo clip can't be painted.") }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let p = made else { throw AppError("The demo clip can't be painted.") }
            CVPixelBufferLockBaseAddress(p, [])
            if let c = CGContext(
                data: CVPixelBufferGetBaseAddress(p), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(p), space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            {
                c.scaleBy(x: Double(width) / 16, y: Double(width) / 16)
                draw(c, Double(i) / Double(fps))
            }
            CVPixelBufferUnlockBaseAddress(p, [])
            guard paint.append(p, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
            else { throw w.error ?? AppError("The demo clip can't be written.") }
        }
        v.markAsFinished()
        try await heard
        await w.finishWriting()
        if w.status != .completed { throw w.error ?? AppError("The demo clip can't be finished.") }
    }

    /// Soft wind that comes and goes.
    private struct Wind {
        var r: Seed
        var low = 0.0
        init(_ s: UInt64) { r = Seed(s) }
        mutating func blow(_ n: Int, at first: Int) throws -> CMSampleBuffer {
            var x = [Int16](repeating: 0, count: n)
            for i in 0..<n {
                low += (Double.random(in: -1...1, using: &r) - low) * 0.05
                x[i] = Int16(low * (0.5 + 0.3 * sin(Double(first + i) / 48000 * 1.7)) * 16000)
            }
            var kind = AudioStreamBasicDescription(
                mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
                mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
            var format: CMFormatDescription?
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &kind, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format)
            let block = try CMBlockBuffer(length: n * 2)
            try x.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            return try CMSampleBuffer(
                dataBuffer: block, formatDescription: format!, numSamples: n,
                presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: 48000), packetDescriptions: [])
        }
    }
}
