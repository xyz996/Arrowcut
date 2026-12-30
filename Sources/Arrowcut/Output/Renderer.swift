import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

final class FrameSource {
    private let reader: AVAssetReader, out: AVAssetReaderTrackOutput
    private var cur: CMSampleBuffer?, next: CMSampleBuffer?
    private let clip: Clip
    init(_ clip: Clip, from: Double, length: Double) async throws {
        self.clip = clip
        let a = AVURLAsset(url: clip.url)
        guard let t = try await a.loadTracks(withMediaType: .video).first else {
            throw AppError("No picture in \(clip.url.lastPathComponent).")
        }
        reader = try AVAssetReader(asset: a)
        out = AVAssetReaderTrackOutput(
            track: t,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: clip.isHDR
                    ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0, from - 0.05), preferredTimescale: 60000),
            duration: CMTime(seconds: length + 0.3, preferredTimescale: 60000))
        guard reader.startReading() else {
            throw AppError("Couldn't open \(clip.url.lastPathComponent). \(reader.error?.localizedDescription ?? "")")
        }
        next = out.copyNextSampleBuffer()
    }
    /// Upright frame showing at a source time; the last frame is held if the clip runs out.
    func image(at t: Double) -> CIImage? {
        while let n = next, cur == nil || n.presentationTimeStamp.seconds <= t + 0.004 {
            cur = n
            next = out.copyNextSampleBuffer()
        }
        return cur.flatMap(raw).map { Self.upright($0, clip.transform) }
    }
    private func raw(_ b: CMSampleBuffer) -> CIImage? {
        CMSampleBufferGetImageBuffer(b).map {
            CIImage(cvPixelBuffer: $0, options: clip.isHDR ? [.toneMapHDRtoSDR: true] : [:])
        }
    }

    private var pair: (a: Between.Still, b: Between.Still)?
    /// The picture for one film frame of a shot that runs at this speed. Slow motion gets pictures in between where the clip
    /// has too few of its own. A time-lapse takes single frames: blending the ones it runs over looks like ghosts.
    func image(at t: Double, speed: Double, _ maker: inout Between?) async -> CIImage? {
        let plain = image(at: t)
        guard speed * clip.fps < 24, let a = cur, let b = next, let first = raw(a), let second = raw(b) else {
            return plain
        }
        let ta = a.presentationTimeStamp.seconds
        let tb = b.presentationTimeStamp.seconds
        let part = (t - ta) / max(0.001, tb - ta)
        if part < 0.05 { return plain }
        if part > 0.95 { return Self.upright(second, clip.transform) }
        let w = Int(first.extent.width)
        let h = Int(first.extent.height)
        if maker == nil || maker!.width != w || maker!.height != h {
            maker = nil
            maker = Between(w, h)
            pair = nil
        }
        guard let maker else { return plain }
        if pair?.a.time != ta || pair?.b.time != tb {
            guard let x = pair?.b.time == ta ? pair!.b : maker.still(first, ta), let y = maker.still(second, tb) else {
                return plain
            }
            pair = (x, y)
        }
        return await maker.picture(pair!.a, pair!.b, part).map { Self.upright($0, clip.transform) } ?? plain
    }
    /// Track transforms use a top-left origin, Core Image a bottom-left one.
    static func upright(_ raw: CIImage, _ tr: CGAffineTransform) -> CIImage {
        let i = raw.transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -raw.extent.height))
            .transformed(by: tr)
        let e = i.extent
        return i.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(
            by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -e.height))
    }
    func stop() { reader.cancelReading() }
}

struct Target: Sendable {
    var url: URL
    var width: Int
    var height: Int
    var vertical: Bool { height > width }
}

enum Renderer {
    static let fps = 30.0

    /// Fill the frame around a point, as large as the source allows.
    static func reframe(_ i: CIImage, _ w: Int, _ h: Int, center c: CGPoint, zoom: Double) -> CIImage {
        let W = i.extent.width
        let H = i.extent.height
        let ar = Double(w) / Double(h)
        var cw = W
        var ch = H
        if W / H > ar { cw = H * ar } else { ch = W / ar }
        cw /= zoom
        ch /= zoom
        let x = clamp(c.x * W - cw / 2, 0, W - cw)
        let y = clamp(c.y * H - ch / 2, 0, H - ch)
        let k = Double(w) / cw
        var o = i.clampedToExtent().transformed(by: CGAffineTransform(translationX: -x, y: -y))
        if k < 0.6 {
            o = o.cropped(to: CGRect(x: -8, y: -8, width: cw + 16, height: ch + 16))
            let f = CIFilter.lanczosScaleTransform()
            f.inputImage = o
            f.scale = Float(k)
            f.aspectRatio = 1
            o = f.outputImage!
        } else {
            o = o.samplingLinear().transformed(by: CGAffineTransform(scaleX: k, y: k))
        }
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        if k > 1.15 {
            let s = CIFilter.unsharpMask()
            s.inputImage = o
            s.radius = 2.2
            s.intensity = 0.45
            o = s.outputImage!
        }
        return o.cropped(to: r)
    }

    /// Bits a second. Long films would get huge otherwise, and this is still twice what YouTube asks for.
    static func rate(_ length: Double, big: Bool) -> Double { length > 600 ? (big ? 50e6 : 16e6) : big ? 70e6 : 24e6 }
    /// About how many bytes the films will take.
    static func size(_ length: Double, _ s: Settings) -> Double {
        (rate(length, big: s.fourK) + 256e3) / 8 * length * ((s.landscape ? 1 : 0) + (s.vertical ? 1 : 0))
    }
    /// About how many seconds it takes to make them.
    static func time(_ length: Double, _ s: Settings) -> Double {
        length * (s.landscape && s.vertical ? 0.32 : 0.2) * (s.fourK ? 3 : 1)
    }

    static func fadeOut(_ s: Settings) -> Double { s.template == .fast ? 0.5 : 1.0 }

    /// One finished frame, `at` seconds into its shot and `left` seconds before the film ends.
    static func picture(
        _ img: CIImage?, _ s: Shot, _ gamma: Double, _ grader: Grader, _ w: Int, _ h: Int, at: Double, left: Double,
        fadeOut: Double
    ) -> CIImage {
        var light = min(1, left / max(fadeOut, 0.01))
        if s.blackLead > 0, at >= s.length - s.blackLead - 1e-6 { light = 0 }
        guard let img, light > 0 else {
            return CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let p = clamp(at / max(s.length - 1 / fps, 1 / fps), 0, 1)
        let ctr = CGPoint(x: s.c0.x + (s.c1.x - s.c0.x) * p, y: s.c0.y + (s.c1.y - s.c0.y) * p)
        let o = grader.apply(reframe(img, w, h, center: ctr, zoom: 1 + s.push * p), gamma: gamma)
        guard light < 1 else { return o }
        let m = CIFilter.colorMatrix()
        m.inputImage = o
        m.rVector = CIVector(x: light, y: 0, z: 0, w: 0)
        m.gVector = CIVector(x: 0, y: light, z: 0, w: 0)
        m.bVector = CIVector(x: 0, y: 0, z: light, w: 0)
        return m.outputImage!
    }

    static func film(
        _ shots: [Shot], _ info: [ClipInfo], _ grader: Grader, audio: URL, targets: [Target], titles s0: Settings,
        fadeOut: Double,
        progress: @Sendable (Double, CGImage?, Int) -> Void
    ) async throws {
        let sound = AVURLAsset(url: audio)
        guard let at = try await sound.loadTracks(withMediaType: .audio).first else {
            throw AppError("The sound mix is empty.")
        }
        var outs:
            [(
                AVAssetWriter, AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor, AVAssetWriterInput,
                AVAssetReader, AVAssetReaderTrackOutput
            )] = []
        for t in targets {
            let w = try AVAssetWriter(outputURL: t.url, fileType: .mp4)
            w.shouldOptimizeForNetworkUse = true
            let v = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: t.width, AVVideoHeightKey: t.height,
                    AVVideoColorPropertiesKey: [
                        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                    ],
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: Int(rate(shots.last!.to, big: max(t.width, t.height) > 2000)),
                        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoMaxKeyFrameIntervalKey: 60,
                        AVVideoExpectedSourceFrameRateKey: 30,
                    ],
                ])
            v.expectsMediaDataInRealTime = false
            let ad = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: v,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: t.width, kCVPixelBufferHeightKey as String: t.height,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ])
            let a = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 256_000,
                ])
            w.add(v)
            w.add(a)
            let r = try AVAssetReader(asset: sound)
            let ro = AVAssetReaderTrackOutput(track: at, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
            r.add(ro)
            r.startReading()
            guard w.startWriting() else { throw w.error ?? AppError("Couldn't create \(t.url.lastPathComponent).") }
            w.startSession(atSourceTime: .zero)
            outs.append((w, v, ad, a, r, ro))
        }
        do {
            let titles = targets.map { Titles(s0, end: shots.last!.to, width: $0.width, height: $0.height) }
            let total = Int((shots.last!.to * fps).rounded())
            var f = 0
            var maker: Between?
            var ended = Set<Int>()
            /// Hands the next piece of sound to a file, closing the track when it runs out.
            func feed(_ i: Int) -> Double? {
                let o = outs[i]
                guard !ended.contains(i), o.3.isReadyForMoreMediaData else { return nil }
                guard let b = o.5.copyNextSampleBuffer() else {
                    o.3.markAsFinished()
                    ended.insert(i)
                    return nil
                }
                o.3.append(b)
                return b.presentationTimeStamp.seconds
            }
            for (si, s) in shots.enumerated() {
                let first = Int((s.from * fps).rounded())
                let n = Int((s.to * fps).rounded()) - first
                let c = info[s.clip]
                let src = try await FrameSource(c.clip, from: s.start, length: s.length * s.speed)
                defer { src.stop() }
                for k in 0..<n {
                    try Task.checkCancellation()
                    // Sound is fed alongside so neither side stalls the file.
                    if f % 15 == 0 { for i in outs.indices { while let t = feed(i), t < Double(f) / fps + 1 {} } }
                    for (i, o) in outs.enumerated() {
                        var waited = 0
                        while !o.1.isReadyForMoreMediaData {
                            if o.0.status == .failed { throw o.0.error ?? AppError("Writing the video failed.") }
                            _ = feed(i)
                            waited += 1
                            if waited > 15000 { throw AppError("The video encoder stopped responding. Try again.") }
                            try await Task.sleep(for: .milliseconds(2))
                        }
                    }
                    let sec = Double(k) / fps
                    let at = s.source(at: sec)
                    let pace = s.pace(at: sec)
                    // On the way into and out of slow motion pictures in between keep it from stuttering.
                    let img =
                        s.speed >= 1
                        ? nil
                        : await src.image(at: at, speed: s.hit != nil && pace < 0.97 ? min(pace, 0.7) : pace, &maker)
                    try autoreleasepool {
                        let img = s.speed >= 1 ? src.image(at: at) : img
                        let left = shots.last!.to - Double(f) / fps
                        for (i, t) in targets.enumerated() {
                            var pb: CVPixelBuffer?
                            guard let pool = outs[i].2.pixelBufferPool else {
                                throw AppError("The video encoder isn't available.")
                            }
                            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                            guard let pb else { throw AppError("Ran out of video memory.") }
                            let r = CGRect(x: 0, y: 0, width: t.width, height: t.height)
                            var o = picture(
                                img, s, c.gamma, grader, t.width, t.height, at: sec, left: left, fadeOut: fadeOut)
                            if let w = titles[i] { o = w.over(o, at: Double(f) / fps) }
                            Grader.context.render(o, to: pb, bounds: r, colorSpace: Grader.space)
                            if i == 0, f % 15 == 0 {
                                progress(
                                    Double(f) / Double(total),
                                    Grader.context.createCGImage(
                                        o.transformed(
                                            by: CGAffineTransform(
                                                scaleX: 960 / Double(max(t.width, t.height)),
                                                y: 960 / Double(max(t.width, t.height)))),
                                        from: CGRect(
                                            x: 0, y: 0, width: 960 * t.width / max(t.width, t.height),
                                            height: 960 * t.height / max(t.width, t.height)), format: .RGBA8,
                                        colorSpace: Grader.space), si)
                            }
                            guard
                                outs[i].2.append(pb, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
                            else { throw outs[i].0.error ?? AppError("Writing the video failed.") }
                        }
                    }
                    f += 1
                }
            }
            for (i, o) in outs.enumerated() {
                o.1.markAsFinished()
                while !ended.contains(i) {
                    if o.0.status == .failed { throw o.0.error ?? AppError("Writing the video failed.") }
                    if feed(i) == nil { try await Task.sleep(for: .milliseconds(1)) }
                }
                await o.0.finishWriting()
                if o.0.status != .completed { throw o.0.error ?? AppError("Finishing the video failed.") }
            }
        } catch {
            outs.forEach { $0.0.cancelWriting() }
            throw error
        }
    }

    /// Whole clip with the look applied, original size and sound.
    static func colored(_ c: ClipInfo, _ g: Grader, to url: URL, progress: @escaping @Sendable (Double) -> Void)
        async throws
    {
        let a = AVURLAsset(url: c.clip.url)
        let gamma = c.gamma
        let vc = try await AVMutableVideoComposition.videoComposition(with: a) { r in
            r.finish(with: g.apply(r.sourceImage, gamma: gamma), context: Grader.context)
        }
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        guard let e = AVAssetExportSession(asset: a, presetName: AVAssetExportPresetHighestQuality) else {
            throw AppError("Can't export \(c.clip.url.lastPathComponent).")
        }
        e.videoComposition = vc
        let watch = Task {
            for await s in e.states(updateInterval: 0.3) {
                if case .exporting(let p) = s { progress(p.fractionCompleted) }
            }
        }
        defer { watch.cancel() }
        try await e.export(to: url, as: .mp4)
    }
}
