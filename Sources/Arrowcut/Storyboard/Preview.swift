import AVFoundation
import Combine
import CoreImage

/// Tells the preview what to paint during one shot.
final class ShotCut: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange, enablePostProcessing = false, containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?, passthroughTrackID = kCMPersistentTrackID_Invalid
    let shot: Shot, turn: CGAffineTransform, gamma: Double, grader: Grader, titles: Titles?, end: Double,
        fadeOut: Double
    init(
        _ range: CMTimeRange, _ track: CMPersistentTrackID, _ shot: Shot, _ c: ClipInfo, _ grader: Grader,
        _ titles: Titles? = nil, end: Double, fadeOut: Double
    ) {
        timeRange = range
        requiredSourceTrackIDs = [NSNumber(value: track)]
        self.shot = shot
        turn = c.clip.transform
        gamma = c.gamma
        self.grader = grader
        self.titles = titles
        self.end = end
        self.fadeOut = fadeOut
    }
    /// The same footage, framed for another shot.
    init(_ o: ShotCut, _ shot: Shot) {
        timeRange = o.timeRange
        requiredSourceTrackIDs = o.requiredSourceTrackIDs
        self.shot = shot
        turn = o.turn
        gamma = o.gamma
        grader = o.grader
        titles = o.titles
        end = o.end
        fadeOut = o.fadeOut
    }
}

/// Frames and colors the preview with the same code as the finished video.
final class ShotPainter: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    func renderContextChanged(_ c: AVVideoCompositionRenderContext) {}
    func startRequest(_ r: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let c = r.videoCompositionInstruction as? ShotCut, let id = r.sourceTrackIDs.first,
                let out = r.renderContext.newPixelBuffer()
            else { return r.finish(with: AppError("The preview couldn't be drawn.")) }
            let size = r.renderContext.size
            let now = r.compositionTime.seconds
            let img = r.sourceFrame(byTrackID: id.int32Value).map {
                FrameSource.upright(CIImage(cvPixelBuffer: $0), c.turn)
            }
            var o = Renderer.picture(
                img, c.shot, c.gamma, c.grader, Int(size.width), Int(size.height), at: now - c.shot.from,
                left: c.end - now, fadeOut: c.fadeOut)
            if let w = c.titles { o = w.over(o, at: now) }
            Grader.context.render(o, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: Grader.space)
            r.finish(withComposedVideoFrame: out)
        }
    }
}

/// Plays the film before it exists, straight from the original clips.
@MainActor final class Preview: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var playing = false
    @Published private(set) var time = 0.0
    private(set) var whole = false  // playing on through the film rather than one shot
    private var sources: [Int: (AVURLAsset, AVAssetTrack, AVAssetTrack?)] = [:]
    private var watch: Any?, status: AnyCancellable?, end = 0.0
    private var music: (parts: [Part], track: AVURLAsset)?  // a track is only usable while its asset is kept
    private var songs: [URL: (AVURLAsset, AVAssetTrack?)] = [:]
    private var spent: [URL] = []  // music files of earlier cuts, kept until nothing plays them
    private var closed = false

    init() {
        player.actionAtItemEnd = .pause
        watch = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
            [weak self] t in
            MainActor.assumeIsolated {
                self?.time = t.seconds
                self?.lean(t.seconds)
            }
        }
        status = player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] s in
            MainActor.assumeIsolated {
                let on = s != .paused
                if self?.playing != on { self?.playing = on }
            }
        }
    }
    /// Stops for good and removes the temporary music file.
    func close() {
        player.replaceCurrentItem(with: nil)
        if let watch { player.removeTimeObserver(watch) }
        watch = nil
        closed = true
        if let music { spent.append(music.track.url) }
        music = nil
        clear()
    }
    private func clear() {
        for u in spent { try? FileManager.default.removeItem(at: u) }
        spent = []
    }
    /// The music as it is cut now, in a temporary file.
    private func soundtrack(_ score: Score) async throws -> AVURLAsset? {
        guard score.reel != nil else { return nil }
        let parts = score.parts
        if let music, music.parts == parts { return music.track }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(
            "arrowcut-preview-\(UUID().uuidString).caf")
        try await Task.detached(priority: .userInitiated) { try score.pcm().write(u) }.value
        if closed || Task.isCancelled {
            try? FileManager.default.removeItem(at: u)
            throw CancellationError()
        }
        if let music { spent.append(music.track.url) }
        let a = AVURLAsset(url: u)
        music = (parts, a)
        return a
    }

    /// Puts new shots in the player and stays at the same time.
    func load(_ shots: [Shot], _ info: [ClipInfo], _ s: Settings, _ score: Score, tall: Bool) async throws {
        let item = try await film(shots, info, s, score, tall: tall)
        try Task.checkCancellation()
        end = shots.last?.to ?? 0
        player.replaceCurrentItem(with: item)
        clear()
    }

    /// Puts one whole clip in the player, framed and colored the way the film would show the piece between `x.from` and `x.to`.
    func open(_ x: Shot, _ info: [ClipInfo], _ s: Settings, tall: Bool) async throws {
        var loud = s
        loud.naturalSound = true
        let item = try await film([Self.all(x, info)], info, loud, .silent, tall: tall, as: x)
        try Task.checkCancellation()
        end = Self.all(x, info).to
        player.replaceCurrentItem(with: item)
    }
    static func all(_ x: Shot, _ info: [ClipInfo]) -> Shot {
        Shot(
            clip: x.clip, start: 0, speed: 1, from: 0,
            to: (info[x.clip].clip.duration * Renderer.fps).rounded(.down) / Renderer.fps, c0: x.c0, c1: x.c1, push: 0)
    }
    /// Frames the clip for another piece of it.
    func reframe(_ x: Shot) {
        guard let item = player.currentItem,
            let look = item.videoComposition?.mutableCopy() as? AVMutableVideoComposition,
            let old = look.instructions.first as? ShotCut
        else { return }
        look.instructions = [ShotCut(old, x)]
        item.videoComposition = look
    }

    /// `piece` is given for a whole clip: it keeps its own time and is framed for that piece.
    func film(_ shots: [Shot], _ info: [ClipInfo], _ s: Settings, _ score: Score, tall: Bool, as piece: Shot? = nil)
        async throws -> AVPlayerItem
    {
        let film = AVMutableComposition()
        let grader = Grader(s.look, s.strength)
        let end = shots.last?.to ?? 0
        guard let v = film.addMutableTrack(withMediaType: .video, preferredTrackID: 1) else {
            throw AppError("The preview isn't available.")
        }
        let n = s.naturalSound || !s.usesMusic ? film.addMutableTrack(withMediaType: .audio, preferredTrackID: 2) : nil
        func at(_ t: Double) -> CMTime { CMTime(value: CMTimeValue((t * Renderer.fps).rounded()) * 20, timescale: 600) }
        var cuts: [ShotCut] = []
        let titles = piece == nil ? Titles(s, end: end, width: tall ? 720 : 1280, height: tall ? 1280 : 720) : nil
        for x in shots {
            let c = info[x.clip]
            let (_, picture, sound) = try await source(x.clip, c.clip)
            let slot = CMTimeRange(start: at(x.from), end: at(x.to))
            let want = CMTimeRange(
                start: CMTime(seconds: x.start, preferredTimescale: 60000),
                duration: CMTime(seconds: x.length * x.speed, preferredTimescale: 60000))
            func add(_ t: AVAssetTrack, _ to: AVMutableCompositionTrack, _ want: CMTimeRange) async throws {
                let have = want.intersection(try await t.load(.timeRange))
                guard have.duration > .zero else { return }
                if piece != nil { return try to.insertTimeRange(have, of: t, at: have.start) }
                try to.insertTimeRange(have, of: t, at: slot.start)
                if have.duration != slot.duration {
                    to.scaleTimeRange(
                        CMTimeRange(start: slot.start, duration: have.duration), toDuration: slot.duration)
                }
            }
            if x.hit != nil {
                // In steps small enough to look like one smooth change.
                for (f, t) in Self.steps(x) {
                    let part = CMTimeRange(
                        start: CMTime(seconds: x.source(at: Double(f) / Renderer.fps), preferredTimescale: 60000),
                        end: CMTime(seconds: x.source(at: Double(t) / Renderer.fps), preferredTimescale: 60000))
                    let to = CMTimeRange(
                        start: slot.start + CMTime(value: CMTimeValue(f) * 20, timescale: 600),
                        end: slot.start + CMTime(value: CMTimeValue(t) * 20, timescale: 600))
                    for (track, into) in [(picture, v)] + (sound.flatMap { s in n.map { [(s, $0)] } } ?? []) {
                        let have = part.intersection(try await track.load(.timeRange))
                        guard have.duration > .zero else { continue }
                        try into.insertTimeRange(have, of: track, at: to.start)
                        into.scaleTimeRange(
                            CMTimeRange(start: to.start, duration: have.duration), toDuration: to.duration)
                    }
                }
                cuts.append(ShotCut(slot, v.trackID, x, c, grader, titles, end: end, fadeOut: Renderer.fadeOut(s)))
                continue
            }
            try await add(picture, v, want)
            // A time-lapse is silent under music. Without music it keeps the sound of the place, at its own speed.
            if let n, let sound, x.speed <= 1 || !s.usesMusic {
                try? await add(sound, n, x.speed <= 1 ? want : CMTimeRange(start: want.start, duration: slot.duration))
            }
            cuts.append(
                ShotCut(
                    slot, v.trackID, piece ?? x, c, grader, titles, end: piece == nil ? end : .infinity,
                    fadeOut: Renderer.fadeOut(s)))
        }
        let mix = AVMutableAudioMix()
        if let n {
            let p = AVMutableAudioMixInputParameters(track: n)
            p.setVolume(s.usesMusic && piece == nil && s.template != .vlog ? 0.25 : 1, at: .zero)
            mix.inputParameters = [p]
        }
        if score.length > Music.whole, let m = film.addMutableTrack(withMediaType: .audio, preferredTrackID: 3) {
            // Writing long music out after every change would take too long: play its parts from the songs themselves.
            var t = 0.0
            let level = AVMutableAudioMixInputParameters(track: m)
            for p in score.parts {
                for x in score.reel!.pieces(p.from, p.to) {
                    guard let u = x.song.url, t + x.at < end else { continue }
                    if songs[u] == nil {
                        let a = AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                        songs[u] = (a, try await a.loadTracks(withMediaType: .audio).first)
                    }
                    guard let song = songs[u]?.1 else { continue }
                    let range = CMTimeRange(
                        start: CMTime(seconds: x.from, preferredTimescale: 48000),
                        duration: CMTime(seconds: min(x.length, end - t - x.at), preferredTimescale: 48000))
                    let to = CMTime(seconds: max(0, t + x.at), preferredTimescale: 48000)
                    if m.timeRange.end < to { m.insertEmptyTimeRange(CMTimeRange(start: m.timeRange.end, end: to)) }
                    try m.insertTimeRange(range.intersection(try await song.load(.timeRange)), of: song, at: to)
                }
                t += p.length
            }
            if s.template == .vlog, s.naturalSound {
                // Quiet while a clip has something to say.
                var now: Float?
                for x in shots {
                    let v = info[x.clip].clip.hasAudio ? min(1, 0.032 / score.loud) : min(1, 0.1 / score.loud)
                    if v != now {
                        level.setVolumeRamp(
                            fromStartVolume: now ?? v, toEndVolume: v,
                            timeRange: CMTimeRange(start: at(x.from), duration: CMTime(value: 24, timescale: 30)))
                        now = v
                    }
                }
            }
            mix.inputParameters += [level]
        } else if let track = try await soundtrack(score),
            let t = try await track.loadTracks(withMediaType: .audio).first,
            let m = film.addMutableTrack(withMediaType: .audio, preferredTrackID: 3)
        {
            try m.insertTimeRange(CMTimeRange(start: .zero, duration: at(end)), of: t, at: .zero)
            if s.template == .vlog, s.naturalSound {
                let level = AVMutableAudioMixInputParameters(track: m)
                level.setVolume(min(1, 0.05 / score.loud), at: .zero)
                mix.inputParameters += [level]
            }
        }
        let look = AVMutableVideoComposition()
        look.customVideoCompositorClass = ShotPainter.self
        look.frameDuration = CMTime(value: 1, timescale: 30)
        look.renderSize = tall ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720)
        look.instructions = cuts
        look.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        look.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        look.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let item = AVPlayerItem(asset: film)
        item.videoComposition = look
        item.audioMix = mix
        item.audioTimePitchAlgorithm = .varispeed  // deep, as in the finished video
        return item
    }
    /// The film frames between which a shot runs at about one speed.
    private static func steps(_ x: Shot) -> [(Int, Int)] {
        let n = Int((x.length * Renderer.fps).rounded())
        var out: [(Int, Int)] = []
        var from = 0
        var v = x.pace(at: 0)
        for k in 1...max(1, n) {
            let p = x.pace(at: Double(k) / Renderer.fps)
            if k == n || abs(p - v) > 0.06 * v {
                out.append((from, k))
                from = k
                v = p
            }
        }
        return out
    }
    private func source(_ i: Int, _ c: Clip) async throws -> (AVURLAsset, AVAssetTrack, AVAssetTrack?) {
        if let s = sources[i] { return s }
        let a = AVURLAsset(url: c.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let v = try await a.loadTracks(withMediaType: .video).first else {
            throw AppError("Couldn't open \(c.url.lastPathComponent).")
        }
        let s = (a, v, try await a.loadTracks(withMediaType: .audio).first)
        sources[i] = s
        return s
    }

    // MARK: Playing

    private func seek(_ t: Double) {
        time = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    /// A whole clip runs as fast as the shot will. Time-lapses are silent.
    var pace = 1.0 {
        didSet {
            player.defaultRate = Float(pace)
            player.isMuted = pace > 1
            if player.rate > 0 { player.rate = player.defaultRate }
        }
    }
    /// Or slows down for one moment.
    var hit: Double? { didSet { if hit != oldValue, player.rate > 0 { player.rate = player.defaultRate } } }
    private func lean(_ t: Double) {
        guard let hit, player.rate > 0 else { return }
        let v = Float(Bend.speed(t + 0.025 - hit))
        if abs(v - player.rate) > 0.03 { player.rate = v }
    }
    private var aim: Double?, seeking = false
    /// Follows a hand on the timeline: always on its way to the latest place, one step at a time.
    func scrub(_ t: Double) {
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
        time = t
        aim = t
        if !seeking { chase() }
    }
    private func chase() {
        guard let t = aim else { return }
        aim = nil
        seeking = true
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in
            Task { @MainActor in
                self?.seeking = false
                self?.chase()
            }
        }
    }
    /// Shows one shot, and plays it to its end if asked.
    func show(_ x: Shot, play: Bool) {
        whole = false
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: x.to - 1 / Renderer.fps, preferredTimescale: 600)
        seek(x.from)
        if play { player.play() }
    }
    /// Plays on through the film from here, or stops.
    func toggle() {
        if player.timeControlStatus != .paused {
            player.pause()
            return
        }
        whole = true
        player.currentItem?.forwardPlaybackEndTime = .invalid
        if time > end - 0.15 { seek(0) }
        player.play()
    }
    func pause() { player.pause() }
}
