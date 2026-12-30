import AVFoundation
import SoundAnalysis

/// Finds out when somebody is speaking, so that a vlog doesn't cut them off. Everything stays on this Mac.
enum Voice {
    /// Listens to the clips that weren't listened to yet.
    static func listen(_ info: inout [ClipInfo], tell: @escaping @Sendable (Double, String) -> Void) async throws
        -> Bool
    {
        let todo = info.indices.filter { info[$0].talk == nil }
        guard !todo.isEmpty else { return false }
        let clips = todo.map { ($0, info[$0].clip) }
        let all = max(1, clips.map(\.1.duration).reduce(0, +))
        let meter = Meter()
        let found = try await withThrowingTaskGroup(of: (Int, [Part]).self) { g in
            var it = clips.makeIterator()
            var out: [(Int, [Part])] = []
            func go() {
                if let (i, c) = it.next() {
                    g.addTask {
                        let t = c.hasAudio ? await talk(c) : []
                        try Task.checkCancellation()
                        tell(meter.set(i, c.duration) / all, c.url.lastPathComponent)
                        return (i, t)
                    }
                }
            }
            for _ in 0..<4 { go() }
            while let x = try await g.next() {
                out.append(x)
                go()
            }
            return out
        }
        for (i, t) in found { info[i].talk = t }
        return true
    }

    private final class Ear: NSObject, SNResultsObserving {
        var spans: [Part] = []
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult, let s = r.classification(forIdentifier: "speech"),
                s.confidence > 0.55
            else { return }
            let a = r.timeRange.start.seconds
            let b = r.timeRange.end.seconds
            // The window is wider than a word: a short pause doesn't end a sentence.
            if let l = spans.last, a < l.to + 0.6 {
                spans[spans.count - 1].to = max(l.to, b)
            } else {
                spans.append(Part(from: a, to: b))
            }
        }
        func request(_ request: SNRequest, didFailWithError error: any Error) {}
    }
    static func talk(_ c: Clip) async -> [Part] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { Task { done.resume(returning: await hear(c)) } }
        }
    }
    private static func hear(_ c: Clip) async -> [Part] {
        let a = AVURLAsset(url: c.url)
        let rate = 16000.0
        guard let t = try? await a.loadTracks(withMediaType: .audio).first, let rd = try? AVAssetReader(asset: a),
            let ask = try? SNClassifySoundRequest(classifierIdentifier: .version1)
        else { return [] }
        let o = AVAssetReaderTrackOutput(
            track: t,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 1,
            ])
        let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let listener = SNAudioStreamAnalyzer(format: f)
        let ear = Ear()
        ask.windowDuration = CMTime(seconds: 1, preferredTimescale: 16000)
        ask.overlapFactor = 0.5
        guard (try? listener.add(ask, withObserver: ear)) != nil else { return [] }
        rd.add(o)
        guard rd.startReading() else { return [] }
        var at: AVAudioFramePosition = 0
        while !Task.isCancelled, let s = o.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            let n = CMBlockBufferGetDataLength(b) / 4
            guard n > 0, let p = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n)) else { continue }
            p.frameLength = AVAudioFrameCount(n)
            CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * 4, destination: p.floatChannelData![0])
            listener.analyze(p, atAudioFramePosition: at)
            at += AVAudioFramePosition(n)
        }
        listener.completeAnalysis()
        return ear.spans
    }
}
