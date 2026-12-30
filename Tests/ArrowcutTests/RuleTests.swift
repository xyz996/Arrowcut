import CoreImage
import Foundation
import Testing

@testable import Arrowcut

/// Small pieces that need no footage.
struct RuleTests {
    @Test(
        "Lengths are read the way people write them",
        arguments: [
            ("4", 240), ("4:30", 270), ("1:05:00", 3900), ("90 s", 90), ("90s", 90), ("30 min", 1800), ("1 h", 3600),
            ("1h 20m", 4800), ("1 hour 20 minutes", 4800), ("1.5 h", 5400), ("2,5", 150), ("٤", 240), ("٤:٣٠", 270),
            ("30 دقيقة", 1800), (" 12 : 05 ", 725), ("0:01", 5), ("99 h", 18000),
        ] as [(String, Double)])
    func length(text: String, seconds: Double) { #expect(Settings.length(text) == seconds) }

    @Test(
        "What isn't a length is refused",
        arguments: ["", "abc", "4 cats", "-3", "0", "1:2:3:4", ":", "4:", "nan", "1e9", "Longest"])
    func noLength(text: String) { #expect(Settings.length(text) == nil) }

    @Test("Slow-mo on release: every moment of the footage is shown once, in order")
    func bend() {
        var last = -Double.infinity
        for k in -200...200 {
            let x = Double(k) / 100
            let f = Bend.film(x)
            #expect(f > last)
            #expect(abs(Bend.source(f) - x) < 1e-6)
            last = f
        }
        #expect(abs(Bend.speed(0) - Bend.slow) < 1e-9)  // the release itself is in slow motion
        #expect(Bend.speed(-1) == 1 && Bend.speed(1) == 1)  // and it runs as filmed well before and after
    }

    @Test("Settings from another version can still be read")
    func settings() throws {
        var s = Settings()
        s.template = .slow
        s.length = 90
        s.title = "The Archer"
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)) == s)
        let old = try JSONDecoder().decode(
            Settings.self, from: Data(#"{"template": "vlog", "length": 30, "unheard": true}"#.utf8))
        #expect(old.length == 30)
        #expect(old.template == .vlog && old.landscape)
    }

    @Test("Titles stay inside the picture", arguments: Template.allCases)
    func titles(style: Template) throws {
        var s = Settings()
        s.template = style
        s.title = "From the First Arrow to the Gallop"
        s.name = "نادي الرماية"
        s.ending = true
        for (w, h) in [(640, 360), (360, 640)] {
            let t = try #require(Titles(s, end: 20, width: w, height: h))
            let box = CGRect(x: 0, y: 0, width: w, height: h)
            let grey = CIImage(color: .gray).cropped(to: box)
            for at in [2.0, 10, 19] { #expect(t.over(grey, at: at).extent == box) }
        }
    }
}
