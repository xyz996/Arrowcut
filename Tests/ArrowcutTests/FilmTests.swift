import AVFoundation
import CryptoKit
import Foundation
import Testing

@testable import Arrowcut

/// The whole way from a folder to a finished video, with clips painted for the purpose.
@Suite(.serialized) struct FilmTests {
    /// A folder of demo clips that is gone after the test.
    private func footage(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("arrowcut-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Demo.make(in: dir, width: 640, seconds: 6)
        try await body(dir)
    }

    @Test("Every style gives a storyboard that keeps its rules, whatever is changed")
    func storyboards() async throws {
        try await footage { dir in
            let clips = try await Analyzer.scan(dir).clips
            #expect(clips.count == Demo.scenes.count)
            var seen: Draft?
            for style in Template.allCases {
                var s = Settings()
                s.template = style
                s.length = 12
                seen = try await Pipeline.prepare(clips, s, known: seen) { _ in }
                let board = try #require(seen?.board)
                #expect(board.repeats == nil)
                #expect(abs(board.cuts.last! - 12) < 3, "\(style.name) is \(board.cuts.last!) s long")
                #expect((style == .vlog ? vlogRules(board) : decide(board)) == 0, "\(style.name) broke a rule")
            }
        }
    }

    @Test("A video is made, and the footage isn't touched")
    func video() async throws {
        try await footage { dir in
            func sums() throws -> [String: String] {
                try Dictionary(
                    uniqueKeysWithValues: FileManager.default.contentsOfDirectory(
                        at: dir, includingPropertiesForKeys: nil
                    )
                    .filter { $0.pathExtension == "mov" }
                    .map { ($0.lastPathComponent, SHA256.hash(data: try Data(contentsOf: $0)).description) })
            }
            let before = try sums()
            var s = Settings()
            s.length = 10
            s.namedCopies = false
            s.title = "One Arrow"
            s.ending = true
            s.name = "Demo Club"
            let made = try await Pipeline.run(try await Analyzer.scan(dir).clips, in: dir, s) { _ in }
            #expect(made.films.count == 2)
            for film in made.films {
                let a = AVURLAsset(url: film)
                let long = try await a.load(.duration).seconds
                #expect(abs(long - 10) < 2.5, "\(film.lastPathComponent) is \(long) s long")
                #expect(try await a.loadTracks(withMediaType: .video).count == 1)
                #expect(try await a.loadTracks(withMediaType: .audio).count == 1)
            }
            // The credit for the music has to be in the video's description.
            let text = try String(contentsOf: made.folder.appendingPathComponent("YOUTUBE.md"), encoding: .utf8)
            #expect(text.contains("Kevin MacLeod"))
            #expect(try sums() == before)
        }
    }
}
