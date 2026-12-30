import CoreImage
import CoreImage.CIFilterBuiltins
import Metal

enum Look: String, CaseIterable, Identifiable, Sendable, Codable {
    case none, natural, desert, teal, golden, moody, mono
    var id: String { rawValue }
    var name: String {
        switch self {
        case .none: "Original"
        case .natural: "Clean"
        case .desert: "Desert"
        case .teal: "Teal & amber"
        case .golden: "Golden hour"
        case .moody: "Moody"
        case .mono: "Black & white"
        }
    }

    /// One pixel, display-gamma RGB in and out.
    func grade(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        var c = (r, g, b)
        func sat(_ k: Double) {
            let l = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2
            c = (l + (c.0 - l) * k, l + (c.1 - l) * k, l + (c.2 - l) * k)
        }
        func curve(_ k: Double, _ mid: Double = 0.48) {
            func f(_ v: Double) -> Double {
                let x = clamp(v, 0, 1)
                let s = 1 / (1 + exp(-6 * (x - mid)))
                let a = 1 / (1 + exp(6 * mid))
                let z = 1 / (1 + exp(-6 * (1 - mid)))
                return x + (((s - a) / (z - a)) - x) * k
            }
            c = (f(c.0), f(c.1), f(c.2))
        }
        func tone(_ sh: (Double, Double, Double), _ hi: (Double, Double, Double)) {
            let l = clamp(0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2, 0, 1)
            let s = (1 - l) * (1 - l)
            let h = l * l
            c = (c.0 + sh.0 * s + hi.0 * h, c.1 + sh.1 * s + hi.1 * h, c.2 + sh.2 * s + hi.2 * h)
        }
        func range(_ lo: Double, _ hi: Double) {
            c = (lo + c.0 * (hi - lo), lo + c.1 * (hi - lo), lo + c.2 * (hi - lo))
        }
        switch self {
        case .none: break
        case .natural:
            curve(0.28)
            sat(1.06)
        case .desert:
            curve(0.42)
            sat(0.98)
            tone((-0.02, 0, 0.03), (0.035, 0.01, -0.04))
            range(0.015, 0.975)
        case .teal:
            curve(0.45)
            sat(1.02)
            tone((-0.055, 0.015, 0.05), (0.06, 0.015, -0.055))
            range(0.01, 0.98)
        case .golden:
            curve(0.25, 0.44)
            sat(1.08)
            tone((0.02, 0, -0.01), (0.07, 0.03, -0.07))
            range(0.02, 0.985)
        case .moody:
            curve(0.55, 0.54)
            sat(0.72)
            tone((-0.02, 0, 0.035), (0, 0.005, 0.0))
            range(0.02, 0.93)
        case .mono:
            sat(0)
            curve(0.6, 0.5)
            range(0.01, 0.985)
        }
        return (clamp(c.0, 0, 1), clamp(c.1, 0, 1), clamp(c.2, 0, 1))
    }

    func cube(strength k: Double) -> Data {
        let n = 33
        var v = [Float]()
        v.reserveCapacity(n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let i = (Double(r) / 32, Double(g) / 32, Double(b) / 32)
                    let o = grade(i.0, i.1, i.2)
                    v += [Float(i.0 + (o.0 - i.0) * k), Float(i.1 + (o.1 - i.1) * k), Float(i.2 + (o.2 - i.2) * k), 1]
                }
            }
        }
        return v.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// Grades images identically for the live preview and for the final render.
struct Grader: @unchecked Sendable {
    static let space = CGColorSpace(name: CGColorSpace.itur_709)!
    static let context: CIContext = {
        let o: [CIContextOption: Any] = [.workingColorSpace: space, .cacheIntermediates: false]
        return MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: o) } ?? CIContext(options: o)
    }()
    let look: Look
    let strength: Double
    let data: Data
    init(_ look: Look, _ strength: Double) {
        self.look = look
        self.strength = strength
        data = look.cube(strength: strength)
    }

    func apply(_ img: CIImage, gamma: Double) -> CIImage {
        guard look != .none else { return img }
        let e = img.extent
        let lift = CIFilter.gammaAdjust()
        lift.inputImage = img
        lift.power = Float(1 + (gamma - 1) * strength)
        let cube = CIFilter.colorCube()
        cube.inputImage = lift.outputImage
        cube.cubeDimension = 33
        cube.cubeData = data
        let vig = CIFilter.vignetteEffect()
        vig.inputImage = cube.outputImage
        vig.center = CGPoint(x: e.midX, y: e.midY)
        vig.radius = Float(hypot(e.width, e.height) * 0.56)
        vig.intensity = Float(0.32 * strength)
        vig.falloff = 0.35
        return (vig.outputImage ?? img).cropped(to: e)
    }
    func preview(_ cg: CGImage) -> CGImage? {
        let i = CIImage(cgImage: cg)
        return Self.context.createCGImage(apply(i, gamma: 1), from: i.extent, format: .RGBA8, colorSpace: Self.space)
    }
}
