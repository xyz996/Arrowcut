import Foundation
import FoundationModels

@Generable struct Copy: Sendable {
    @Guide(
        description:
            "Three different YouTube titles in Title Case, each a full phrase of 35 to 70 characters that says what happens in the video, no emoji",
        .count(3)) var titles: [String]
    @Guide(description: "Two short plain paragraphs describing the video, under 90 words in total, no hashtags")
    var description: String
    @Guide(description: "Twelve lowercase search tags", .count(12)) var tags: [String]
    @Guide(description: "One caption for a vertical Short, under 90 characters, no hashtags") var shortCaption: String
}

/// Names and the Markdown files for publishing.
enum Kit {
    static let generic: Set<String> = [
        "outdoor", "indoor", "people", "adult", "teen", "child", "structure", "sky", "blue_sky", "cloudy", "night_sky",
        "animal", "mammal", "ungulates", "recreation", "sport", "conveyance", "portal", "machine", "land", "container",
        "material", "wood_processed", "wood_natural", "textile", "clothing", "plant", "foliage", "grass", "tree",
        "fence", "parking_lot", "shoes", "sneaker", "manhole", "wheel", "tire", "rim", "vehicle", "automobile", "car",
        "art", "graffiti", "document", "screenshot", "food", "drink", "tool", "interior_room", "furniture",
        "decoration", "utensil", "consumer_electronics", "light", "building", "shrub", "ground", "soil", "dirt",
        "rocks", "road", "path", "weapon", "housewares", "optical_equipment", "headgear", "hat", "bottle", "door",
        "window", "liquid", "water", "water_body", "celestial_body", "raw_glass", "raw_metal", "textile_fabric",
        "branch", "daytime", "footwear", "bag", "seat", "toy", "body_part", "jeans", "carton",
    ]

    /// Places and weather: fine in a clip's name, but never what the film is about unless there is nothing else.
    static let scenery: Set<String> = [
        "desert", "beach", "ocean", "mountain", "hill", "forest", "field", "agriculture", "sunset_sunrise", "snow",
        "river", "lake", "cliff", "canyon", "farm", "city", "cityscape", "street", "park", "garden", "horizon", "fog",
        "haze", "sun", "shore", "island", "park_bench",
    ]

    /// Things worth naming: seen in several clips, so a single misread never reaches a title.
    static func trusted(_ info: [ClipInfo]) -> Set<String> {
        var n: [String: Int] = [:]
        for c in info {
            for l in c.labels where l.1 > 0.35 && !generic.contains(l.0) { n[l.0, default: 0] += l.1 > 0.6 ? 3 : 1 }
        }
        let need = info.count < 4 ? 1 : max(2, Int((Double(info.count) * 0.12).rounded(.up)))
        return Set(n.filter { $0.value >= need }.keys)
    }
    static func subject(_ labels: [(String, Float)], floor: Float = 0.35) -> [String] {
        var s = labels.filter { $0.1 >= floor && !generic.contains($0.0) }.prefix(3).map(\.0)
        if s.contains("jockey_horse") || s.contains("equestrian") {
            s.removeAll { $0 == "jockey_horse" || $0 == "equestrian" }
            if !s.contains("horse") { s.insert("horse", at: 0) }
        }
        if s.contains("horse"), s.contains("archery") {
            s.removeAll { $0 == "horse" || $0 == "archery" }
            s.insert("horseback archery", at: 0)
        }
        return s.map { $0.replacingOccurrences(of: "_", with: " ") }
    }
    static func slug(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive], locale: nil).lowercased().map {
            $0.isLetter || $0.isNumber ? String($0) : "-"
        }.joined()
            .split(separator: "-").joined(separator: "-")
    }
    static func topicLabels(_ info: [ClipInfo]) -> [String] {
        var all: [String: Float] = [:]
        let ok = trusted(info)
        for c in info { for l in c.labels where l.1 > 0.3 && ok.contains(l.0) { all[l.0, default: 0] += l.1 } }
        if all["horse"] != nil {
            all["jockey_horse"] = nil
            all["equestrian"] = nil
        }
        let acts = all.filter { !scenery.contains($0.key) }
        // Two that count the same must always come in the same order, or a saved storyboard goes on differently.
        return (acts.isEmpty ? all : acts).sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(2).map(\.key)
    }
    static func project(_ info: [ClipInfo]) -> String {
        var all: [String: Float] = [:]
        let ok = trusted(info)
        for c in info { for l in c.labels where l.1 > 0.3 && ok.contains(l.0) { all[l.0, default: 0] += l.1 } }
        let acts = all.filter { !scenery.contains($0.key) }
        let s = subject(
            (acts.isEmpty ? all : acts).map { ($0.key, $0.value) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }, floor: 0.2)
        return s.first ?? "highlights"
    }
    static func nameClips(_ info: inout [ClipInfo]) {
        var used: [String: Int] = [:]
        let ok = trusted(info)
        let bows = topicLabels(info).contains("archery")
        for i in info.indices {
            let c = info[i]
            let l = Dictionary(c.labels, uniquingKeysWith: { a, _ in a })
            let ppl = c.frames.compactMap(\.person)
            let share = Double(ppl.count) / Double(c.frames.count)
            let h = ppl.map(\.height).sorted()
            let mid = h.isEmpty ? 0 : h[h.count / 2]
            let shot =
                c.riding
                ? "riding view"
                : share < 0.12 ? "open view" : mid > 0.5 ? "close-up" : mid > 0.24 ? "medium shot" : "wide shot"
            let sky =
                l["sunset_sunrise"] ?? 0 > 0.25
                ? "sunset"
                : l["night_sky"] ?? 0 > 0.3
                    ? "night"
                    : l["cloudy"] ?? 0 > 0.4
                        ? "clouds" : l["blue_sky"] ?? 0 > 0.4 ? "blue sky" : l["indoor"] ?? 0 > 0.4 ? "indoor" : ""
            let what = subject(c.labels.filter { ok.contains($0.0) || ($0.0 == "horse" || $0.0 == "archery") }).prefix(
                2
            ).joined(separator: " ")
            let draws = bows && c.moments.contains { $0.kind == .aim }
            let base = [
                what.isEmpty ? (draws ? "archery" : share > 0.4 ? "person" : "scene") : what, shot, sky,
                c.clip.fps > 48 ? "slow-mo ready" : "",
            ].filter { !$0.isEmpty }.map(slug).joined(separator: "_")
            used[base, default: 0] += 1
            info[i].name = String(format: "%@_%02d", base, used[base]!)
        }
    }

    static func copy(_ s: Settings, subject: String, info: [ClipInfo], length: Double) async -> Copy {
        let S = subject.prefix(1).uppercased() + subject.dropFirst()
        let T = subject.capitalized
        let by = s.name.isEmpty ? "" : " | \(s.name)"
        let style = s.template.name.lowercased()
        let about = s.topic.isEmpty ? "\(S), filmed on location and cut as a \(style)." : s.topic
        var base = Copy(
            titles: [
                "\(T): \(s.template == .slow ? "A Cinematic Film" : "The Best Moments")\(by)", "\(T)\(by)",
                "This Is \(T)\(by)",
            ], description: about,
            tags: ([subject] + subject.split(separator: " ").map(String.init) + [
                subject + " video", subject + " highlights", "cinematic", "cinematic video", "short film", "action",
                "slow motion",
            ]).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }, shortCaption: "\(S), start to finish.")
        guard case .available = SystemLanguageModel.default.availability else { return base }
        let ok = trusted(info)
        let seen = info.flatMap { Kit.subject($0.labels.filter { ok.contains($0.0) }) }.reduce(into: [String: Int]()) {
            $0[$1, default: 0] += 1
        }.filter { $0.value > 1 || info.count < 4 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(6).map(
            \.key
        ).joined(separator: ", ")
        let ses = LanguageModelSession(
            instructions:
                "You write YouTube text for a video creator. Use only the facts you are given. Never invent places, dates, events, awards, results or people. Describe the action and the feeling of watching it, not a list of objects. Plain, confident wording."
        )
        let ask =
            "Subject: \(subject). \(s.topic.isEmpty ? "" : "About: \(s.topic). ")\(s.name.isEmpty ? "No name is given, so don't mention one. " : "Featuring: \(s.name). ")Things visible in the footage: \(seen). Edit style: \(style), \(length < 90 ? "a short video" : length < 600 ? "a video of a few minutes" : "a long video"). Don't mention how long it is."
        if let r = try? await ses.respond(to: ask, generating: Copy.self).content {
            base.titles =
                (r.titles.map { $0 == $0.uppercased() || $0 == $0.lowercased() ? $0.capitalized : $0 }.filter {
                    $0.count >= 18 && $0.count <= 95 && $0.first?.isUppercase == true
                } + base.titles).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
            if r.description.count > 30 { base.description = r.description }
            base.tags = (base.tags.prefix(5) + r.tags.map { $0.lowercased() }).reduce(into: []) {
                if !$0.contains($1), !$1.isEmpty { $0.append($1) }
            }
            if !r.shortCaption.isEmpty { base.shortCaption = r.shortCaption }
        }
        return base
    }

    /// The credit for the music that is really heard. In long films that can be several tracks.
    static func credit(_ s: Settings, _ used: [URL]) -> String? {
        guard s.customMusic == nil, let first = s.template.track else { return nil }
        let heard = used.compactMap { u in Track.allCases.first { $0.url == u } }
        let all = (heard.isEmpty ? [first] : heard).map { "\"\($0.title)\"" }
        return
            "Music: \(all.count < 2 ? all[0] : all.dropLast().joined(separator: ", ") + " and " + all.last!) by Kevin MacLeod (incompetech.com)\nLicensed under Creative Commons: By Attribution 4.0\nhttps://creativecommons.org/licenses/by/4.0/"
    }

    /// Chapters for YouTube, which wants at least three of them, each ten seconds or longer, the first one at 0:00.
    /// They begin where the film goes on to something else, and the user can still give them better names.
    static func chapters(_ s: Settings, _ shots: [Shot], _ info: [ClipInfo]) -> [(Double, String)] {
        let end = shots.last?.to ?? 0
        let most = clamp(Int(end / 60), 3, 12)
        let least = max(12, end / Double(most) * 0.6)
        let names = info.map(chapter)
        // Of all the places where the clip changes, the ones that part the film most evenly.
        let at = zip(shots, shots.dropFirst()).filter {
            $0.clip != $1.clip && $1.from >= least && end - $1.from >= least
        }.map(\.1.from)
        var out = [0.0]
        for k in 1..<most {
            let want = end * Double(k) / Double(most)
            if let t = at.filter({ $0 - out.last! >= least }).min(by: { abs($0 - want) < abs($1 - want) }) {
                out.append(t)
            }
        }
        // Each is named after what is seen most in it; the same name isn't given twice if there is another.
        var used: [String: Int] = [:]
        return out.enumerated().map { k, t in
            let to = k + 1 < out.count ? out[k + 1] : end
            var seen: [String: Double] = [:]
            for x in shots where x.from < to - 0.01 && x.to > t + 0.01 { seen[names[x.clip], default: 0] += x.length }
            let all = seen.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
            let name = all.first { used[$0] == nil } ?? all.first ?? "Part"
            used[name, default: 0] += 1
            return (t, used[name]! > 1 ? "\(name), part \(used[name]!)" : name)
        }
    }
    /// What a clip shows, in words for people.
    private static func chapter(_ c: ClipInfo) -> String {
        let w = c.name.split(separator: "_").dropLast().map { $0.replacingOccurrences(of: "-", with: " ") }.filter {
            !$0.contains("slow mo")
        }
        let first = w.first ?? "Scene"
        let words = [
            "riding view": "from the saddle", "close up": "up close", "wide shot": "from afar", "sunset": "at sunset",
            "night": "at night", "indoor": "indoors", "clouds": "under clouds", "blue sky": "under a blue sky",
        ]
        return ([first.prefix(1).uppercased() + first.dropFirst()] + w.dropFirst().compactMap { words[$0] }).joined(
            separator: " ")
    }

    static func write(
        to dir: URL, _ s: Settings, _ c: Copy, subject: String, files: [URL], shots: [Shot], drop: Double?,
        info: [ClipInfo], thumbs: [URL], songs: [URL]
    ) throws -> [URL] {
        let tags = c.tags.reduce(into: [String]()) {
            if $0.joined(separator: ", ").count + $1.count < 460 { $0.append($1) }
        }
        let hash =
            ["#" + subject.split(separator: " ").map { $0.capitalized }.joined()]
            + c.tags.dropFirst().prefix(2).map { "#" + $0.split(separator: " ").map { $0.capitalized }.joined() }
        let wide = files.first { $0.lastPathComponent.contains("16x9") }
        let tall = files.first { $0.lastPathComponent.contains("9x16") }
        let end = shots.last?.to ?? 0
        var ch = ""
        if end > 90 {
            let c = chapters(s, shots, info)
            if c.count > 2 { ch = "\n" + c.map { "\(timecode($0.0)) \($0.1)" }.joined(separator: "\n") + "\n" }
        } else if let d = drop, d >= 10, end - d >= 25 {
            ch = "\n0:00 The build-up\n\(timecode(d)) The action\n\(timecode(end - 11)) The finish\n"
        }
        let music =
            s.customMusic.map {
                "Music: \($0.deletingPathExtension().lastPathComponent) (add the artist and licence here)"
            } ?? credit(s, songs)
        let body =
            c.description + "\n" + ch + (music.map { "\n" + $0 + "\n" } ?? "") + "\n" + hash.joined(separator: " ")
        var out: [URL] = []
        func save(_ n: String, _ t: String) throws {
            let u = dir.appendingPathComponent(n)
            try t.write(to: u, atomically: true, encoding: .utf8)
            out.append(u)
        }
        let checks = """
            ## Before you publish
            - [ ] Watch the video once from start to end, with sound
            - [ ] Everyone recognisable in it agreed to be published
            - [ ] You filmed every clip, or have permission to use it
            \(music == nil ? "" : "- [ ] The music credit is still in the description\n")- [ ] Audience: choose whether it is made for kids
            """
        if let wide {
            try save(
                "YOUTUBE.md",
                """
                # YouTube upload

                **File:** `\(wide.lastPathComponent)`
                \(thumbs.isEmpty ? "" : "**Thumbnail:** pick one from the `thumbnails` folder\n")
                ## Title
                \(c.titles.prefix(4).enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))

                ## Description
                ```
                \(body)
                ```

                ## Tags
                ```
                \(tags.joined(separator: ", "))
                ```

                ## Settings
                | Setting | Value |
                |---|---|
                | Category | \(["archery","horse","sport","ball","ski","swim","cycling","run"].contains { subject.contains($0) } ? "Sports" : "People & Blogs") |
                | Video language | English (change it if you speak another) |
                | Comments | On, hold risky ones for review |

                \(checks)

                """)
        }
        if let tall {
            try save(
                "SHORTS.md",
                """
                # Shorts, Reels and TikTok

                **File:** `\(tall.lastPathComponent)` (\(end < 90 ? "\(Int(end)) seconds" : timecode(end)), vertical)
                \(end <= 180 ? "" : "\nYouTube shows vertical videos of up to 3 minutes as Shorts. This one is longer, so it will appear as a normal video.\n")

                ## Caption
                ```
                \(c.shortCaption) \(hash.joined(separator: " "))\(end <= 180 ? " #Shorts" : "")
                ```
                \(music.map { "\n## Add to the description\n```\n\($0)\n```\n" } ?? "")
                \(checks)

                """)
        }
        if let m = music, !files.isEmpty {
            try save(
                "CREDITS.md",
                "# Credits\n\n\(m.replacingOccurrences(of: "\n", with: "  \n"))\n\n"
                    + (s.customMusic == nil
                        ? "This licence allows commercial use and monetised videos as long as the credit stays in the description. The music was cut to fit the edit.\n"
                        : "This is your own music file. Check that its licence covers YouTube.\n"))
        }
        var t =
            "# Clip guide\n\nWhat each original file shows. Your originals keep their names.\n\n| Original | Named by content | Length | Size | Used in the video |\n|---|---|---|---|---|\n"
        for (i, c) in info.enumerated() {
            let use = shots.filter { $0.clip == i }.map { timecode($0.from) }.joined(separator: ", ")
            t +=
                "| \(c.clip.url.lastPathComponent.replacingOccurrences(of: "|", with: "\\|")) | \(c.name) | \(timecode(c.clip.duration)) | \(Int(c.clip.size.width))×\(Int(c.clip.size.height)), \(Int(c.clip.fps.rounded())) fps | \(use.isEmpty ? "No" : "At " + use) |\n"
        }
        try save("CLIPS.md", t)
        return out
    }
}
