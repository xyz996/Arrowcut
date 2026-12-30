import Foundation
import Testing

@testable import Arrowcut

/// The bundled music, cut to a length.
struct MusicTests {
    @Test("Music is as long as the film, and the same every time", arguments: [Template.epic, .fast, .slow])
    func fit(style: Template) async throws {
        var s = Settings()
        s.template = style
        let reel = try await Music.reel(s, atLeast: 42)
        for want in [20.0, 45] {
            let parts = Music.fit(reel, to: want)
            let music = Score(reel, parts).pcm()
            #expect(abs(music.seconds - want) < 3, "\(want) s of \(style.name) became \(music.seconds)")
            #expect(Music.fit(reel, to: want) == parts)
            #expect(Music.beats(music).count > Int(want / 2))
        }
    }

    @Test("Every bundled track is there, with its credit")
    func tracks() throws {
        let notice = try String(contentsOfFile: "Resources/MUSIC.md", encoding: .utf8)
        for t in Track.allCases {
            #expect(t.url != nil, "\(t.title) is missing")
            #expect(notice.contains(t.title))
        }
        #expect(notice.contains("Kevin MacLeod") && notice.contains("creativecommons.org/licenses/by/4.0"))
    }
}
