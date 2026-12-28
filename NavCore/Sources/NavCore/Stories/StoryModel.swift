import Foundation

/// What a story is about. Used for variety and for the category switches in Settings.
public enum StoryCategory: String, Codable, Sendable, CaseIterable {
    case water          // rivers, floods, canals, harbors
    case industry       // coal, oil, mills, shipyards, businesses
    case transport      // railroads, roads, bridges, airports
    case land           // farming, nature, geology
    case people         // writers, scientists, notable people
    case places         // buildings, schools, campuses, neighborhoods
    case sports
    case history        // events, wars, founders, disasters
    case crossing       // short county / river / state line notes
}

public enum StoryKind: String, Codable, Sendable {
    case story, opening, arrival, crossing
}

/// Off / Some / More. More is the default for new installs.
public enum StoryLevel: String, Codable, Sendable, CaseIterable {
    case off, some, more
    /// Minimum quiet time between the end of one story and the start of the next.
    public var gap: Double {
        switch self { case .off: return .infinity; case .some: return 180; case .more: return 60 }
    }
}

public enum StoryVersion: String, Codable, Sendable { case long, short }

public struct StorySource: Codable, Sendable, Equatable {
    public var title: String
    public var url: String
    /// e.g. "CC BY-SA 4.0 (Wikipedia)", "Public domain (NPS)".
    public var license: String
    public init(title: String, url: String, license: String) { self.title = title; self.url = url; self.license = license }
}

/// One story as published in a region file. Text is a list of sentences so playback can resume at a sentence.
public struct Story: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: StoryKind
    public var title: String
    public var area: String
    public var lat: Double
    public var lon: Double
    /// Meters: the story is told while the car is roughly this close to the point.
    public var radius: Double
    public var category: StoryCategory
    /// About 40 seconds and about 15 seconds when spoken.
    public var long: [String]
    public var short: [String]
    public var sources: [StorySource]
    /// "checked" once every claim was matched to a source quote; "unreviewed" until Aiden keeps it.
    public var check: String
    public var review: String
    /// 0...1, higher plays first.
    public var quality: Double
    /// Only tell it when travelling within 60 degrees of one of these headings (e.g. something seen from one side).
    public var headings: [Double]?
    /// Mentions something you can see: daylight only.
    public var visible: Bool
    /// Months (1-12) when it fits, nil for all year.
    public var months: [Int]?
    /// Other story id -> a true, sourced sentence that links the two, said before this story.
    public var links: [String: String]?
    /// "road", "rail" or "any".
    public var mode: String
    /// The Deceased's own aside, said after the long version. A joke, not a fact: it has no source and claims nothing.
    public var joke: String?

    public init(id: String, kind: StoryKind = .story, title: String, area: String = "", lat: Double, lon: Double,
                radius: Double, category: StoryCategory, long: [String], short: [String], sources: [StorySource] = [],
                check: String = "checked", review: String = "unreviewed", quality: Double = 0.5, headings: [Double]? = nil,
                visible: Bool = false, months: [Int]? = nil, links: [String: String]? = nil, mode: String = "any", joke: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.area = area; self.lat = lat; self.lon = lon
        self.radius = radius; self.category = category; self.long = long; self.short = short; self.sources = sources
        self.check = check; self.review = review; self.quality = quality; self.headings = headings; self.visible = visible
        self.months = months; self.links = links; self.mode = mode; self.joke = joke
    }

    public var coordinate: Coordinate { Coordinate(lat: lat, lon: lon) }
    /// Built on the phone from a Wikipedia article's own sentences (WikiStories).
    public var isWikipedia: Bool { id.hasPrefix("wiki-") }
    /// An opening or arrival line that fits anywhere.
    public var isAnywhere: Bool { id.hasPrefix("any-") }
    public func sentences(_ v: StoryVersion) -> [String] { v == .long ? long + (joke.map { [$0] } ?? []) : short }
    /// Voice-pack line id for one sentence: "story.<id>.long.2".
    public func lineID(_ v: StoryVersion, _ sentence: Int) -> String {
        joke != nil && v == .long && sentence == long.count ? jokeLineID : "story.\(id).\(v.rawValue).\(sentence)"
    }
    public var jokeLineID: String { "story.\(id).joke" }
}

/// A published region file: `<region>.json` on the story-data branch.
public struct StoryRegionFile: Codable, Sendable {
    public var v: Int
    public var region: String
    public var built: String
    public var bbox: [Double]          // minLat, minLon, maxLat, maxLon
    public var license: String
    public var stories: [Story]
    public init(v: Int, region: String, built: String, bbox: [Double], license: String, stories: [Story]) {
        self.v = v; self.region = region; self.built = built; self.bbox = bbox; self.license = license; self.stories = stories
    }
    public static func decode(_ data: Data) throws -> StoryRegionFile { try JSONDecoder().decode(StoryRegionFile.self, from: data) }
}

public struct StoryManifest: Codable, Sendable {
    public struct Region: Codable, Sendable { public var id: String; public var name: String; public var bbox: [Double]; public var stories: Int; public var built: String }
    public var v: Int
    public var built: String
    public var regions: [Region]
    public static func decode(_ data: Data) throws -> StoryManifest { try JSONDecoder().decode(StoryManifest.self, from: data) }
}

/// Words a driving story must never contain: they could be heard as directions.
public enum StoryText {
    static let banned = try! NSRegularExpression(
        pattern: #"\b(left|rights?|turn|turns|turned|turning|exit|exits|exited|exiting|merge|merges|merged|merging|mergers?|ahead)\b"#,
        options: [.caseInsensitive])

    /// Splits typed or dictated text into sentences for playback (so it can pause and resume at a sentence).
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = [], cur = ""
        let chars = Array(text.replacingOccurrences(of: "\n", with: " "))
        for (i, ch) in chars.enumerated() {
            cur.append(ch)
            let end = ch == "." || ch == "!" || ch == "?"
            let nextIsSpace = i + 1 >= chars.count || chars[i + 1] == " "
            if end && nextIsSpace {
                let t = cur.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(t) }
                cur = ""
            }
        }
        let t = cur.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { out.append(t) }
        return out
    }

    /// The banned words found in `text`, lowercased, in order.
    public static func directionWords(in text: String) -> [String] {
        let ns = text as NSString
        return banned.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range).lowercased() }
    }

    /// Problems that make a story unfit to publish (empty when fine).
    public static func problems(_ s: Story) -> [String] {
        var out: [String] = []
        if s.long.isEmpty { out.append("no long version") }
        if s.short.isEmpty { out.append("no short version") }
        if s.kind == .story && s.sources.isEmpty { out.append("no sources") }
        if s.radius < 100 || s.radius > 20000 { out.append("radius \(s.radius)") }
        if s.mode != "rail" {
            for line in s.long + s.short + (s.joke.map { [$0] } ?? []) + (s.links.map { Array($0.values) } ?? []) {
                let w = directionWords(in: line)
                if !w.isEmpty { out.append("direction words \(w) in: \(line)") }
            }
        }
        return out
    }
}
