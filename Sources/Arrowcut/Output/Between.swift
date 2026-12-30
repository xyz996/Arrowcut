import AVFoundation
import CoreImage
import VideoToolbox

/// Makes the pictures between two frames of a clip, so that slow motion runs smoothly even if the clip was filmed at a
/// normal frame rate. macOS does the work, on this Mac.
final class Between {
    /// A frame, ready to be worked on.
    struct Still { let buffer: CVPixelBuffer, time: Double, small: [UInt8] }
    private static let format = kCVPixelFormatType_64RGBAHalf
    let width: Int, height: Int
    private let worker = VTFrameProcessor(), stills: CVPixelBufferPool, results: CVPixelBufferPool
    private var last: (Double, Double)?

    init?(_ w: Int, _ h: Int) {
        guard VTFrameRateConversionConfiguration.isSupported,
            let c = VTFrameRateConversionConfiguration(
                frameWidth: w, frameHeight: h, usePrecomputedFlow: false, qualityPrioritization: .normal,
                revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { return nil }
        func pool(_ a: [String: Any]) -> CVPixelBufferPool? {
            var a = a
            var p: CVPixelBufferPool?
            a[kCVPixelBufferPixelFormatTypeKey as String] = Self.format
            a[kCVPixelBufferWidthKey as String] = w
            a[kCVPixelBufferHeightKey as String] = h
            CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &p)
            return p
        }
        guard let s = pool(c.sourcePixelBufferAttributes), let r = pool(c.destinationPixelBufferAttributes),
            (try? worker.startSession(configuration: c)) != nil
        else { return nil }
        width = w
        height = h
        stills = s
        results = r
    }
    deinit { worker.endSession() }

    private func new(_ p: CVPixelBufferPool) -> CVPixelBuffer? {
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, p, &b)
        return b
    }
    func still(_ i: CIImage, _ t: Double) -> Still? {
        guard let b = new(stills) else { return nil }
        Grader.context.render(
            i, to: b, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: Grader.space)
        let w = 32
        let h = 18
        var small = [UInt8](repeating: 0, count: w * h * 4)
        Grader.context.render(
            i.samplingLinear().transformed(
                by: CGAffineTransform(scaleX: Double(w) / Double(width), y: Double(h) / Double(height))),
            toBitmap: &small, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
            colorSpace: Grader.space)
        return Still(buffer: b, time: t, small: small)
    }
    /// Whether the clip itself has a cut between two frames. There is nothing in between then.
    static func cut(_ a: Still, _ b: Still) -> Bool {
        zip(a.small, b.small).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } > a.small.count * 3 / 4 * 42
    }

    /// The picture a part of the way from one frame to the next, or nothing if it can't be made.
    func picture(_ a: Still, _ b: Still, _ part: Double) async -> CIImage? {
        guard !Self.cut(a, b), let o = new(results) else { return nil }
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60000) }
        let mode: VTFrameRateConversionParameters.SubmissionMode =
            last.map {
                $0 == (a.time, b.time) ? .sequentialReferencesUnchanged : $0.1 == a.time ? .sequential : .random
            } ?? .random
        guard let s = VTFrameProcessorFrame(buffer: a.buffer, presentationTimeStamp: time(a.time)),
            let n = VTFrameProcessorFrame(buffer: b.buffer, presentationTimeStamp: time(b.time)),
            let d = VTFrameProcessorFrame(buffer: o, presentationTimeStamp: time(a.time + (b.time - a.time) * part)),
            let p = VTFrameRateConversionParameters(
                sourceFrame: s, nextFrame: n, opticalFlow: nil, interpolationPhase: [Float(part)], submissionMode: mode,
                destinationFrames: [d])
        else { return nil }
        let bad: (any Error)? = await withCheckedContinuation { g in
            worker.process(parameters: p) { _, e in g.resume(returning: e) }
        }
        guard bad == nil else {
            last = nil
            return nil
        }
        last = (a.time, b.time)
        return CIImage(cvPixelBuffer: o, options: [.colorSpace: Grader.space])
    }
}
