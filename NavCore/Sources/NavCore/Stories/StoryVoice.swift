import Foundation

/// One spoken line of a story, with the ID a voice pack files its clip under.
public struct StoryLine: Sendable, Equatable {
    public var id: String
    public var text: String
}

extension Story {
    /// Voice-pack line ID of the sentence that links this story to `from`: "story.<id>.link.<from>".
    public func linkLineID(from: String) -> String { "story.\(id).link.\(from)" }

    /// Every line of one version, from the first sentence.
    public func lines(_ v: StoryVersion) -> [StoryLine] {
        sentences(v).enumerated().map { StoryLine(id: lineID(v, $0.offset), text: $0.element) }
    }
}

extension StoryPlayback {
    /// What this playback says, in order: the linking sentence (if any), then the sentences from `fromSentence`.
    public var lines: [StoryLine] {
        var out: [StoryLine] = []
        if let c = connector, let from = linkedFrom { out.append(StoryLine(id: story.linkLineID(from: from), text: c)) }
        out += story.lines(version).dropFirst(fromSentence)
        return out
    }
}

/// Which voice tells a story. One voice for the whole story: the pack only if it has every line of the version.
public enum StoryVoiceSource: Sendable, Equatable {
    /// Clips in playback order. `skipLink`: the pack has the story but not its linking sentence, so the link is
    /// left out rather than said in a different voice.
    case pack([VoicePackManifest.Clip], skipLink: Bool)
    case apple
}

extension VoicePackManifest {
    /// True if this pack has every line of this version of the story.
    public func hasStory(_ s: Story, _ v: StoryVersion) -> Bool {
        let ids = s.lines(v).map(\.id)
        return !ids.isEmpty && ids.allSatisfy { clips[$0] != nil }
    }

    public func storyVoice(for p: StoryPlayback) -> StoryVoiceSource {
        guard hasStory(p.story, p.version) else { return .apple }
        var out: [Clip] = [], skipLink = false
        if p.connector != nil, let from = p.linkedFrom {
            if let c = clips[p.story.linkLineID(from: from)] { out.append(c) } else { skipLink = true }
        }
        out += p.story.lines(p.version).dropFirst(p.fromSentence).compactMap { clips[$0.id] }
        return .pack(out, skipLink: skipLink)
    }
}

/// Story timing with a voice pack installed: real clip lengths for stories the pack has in full, the
/// estimate (measured on this phone) for the rest.
public struct PackStoryDurations: StoryDurations {
    public var manifest: VoicePackManifest
    public var fallback: EstimatedStoryDurations

    public init(manifest: VoicePackManifest, fallback: EstimatedStoryDurations = EstimatedStoryDurations()) {
        self.manifest = manifest; self.fallback = fallback
    }

    public func durations(_ story: Story, _ version: StoryVersion) -> [Double] {
        guard manifest.hasStory(story, version) else { return fallback.durations(story, version) }
        return story.lines(version).map { (manifest.clips[$0.id]?.duration ?? 0) + VoicePlan.gap }
    }

    public func duration(of text: String) -> Double { fallback.duration(of: text) }

    public func linkDuration(_ story: Story, from: String, text: String) -> Double {
        if let c = manifest.clips[story.linkLineID(from: from)] { return c.duration + VoicePlan.gap }
        // The pack tells this story but has no clip for the link: the link is skipped.
        if manifest.hasStory(story, .long) || manifest.hasStory(story, .short) { return 0 }
        return fallback.duration(of: text)
    }
}

/// Learns how fast Apple's voice actually speaks on this phone, so story timing uses a measured estimate.
/// Feed it each finished sentence; it ignores interrupted or impossible measurements.
public struct SpeechRateMeter: Codable, Sendable, Equatable {
    public private(set) var secondsPerWord: Double
    public private(set) var samples: Int
    public static let range = 0.25...0.6

    public init(secondsPerWord: Double = 0.36) { self.secondsPerWord = secondsPerWord; samples = 0 }

    /// `seconds`: from the synthesizer's start to finish of one sentence of `words` words.
    public mutating func record(words: Int, seconds: Double, sentenceGap: Double = 0.35) {
        guard words >= 3 else { return }
        let perWord = (seconds - 0.3 - sentenceGap) / Double(words)
        // Outside twice the normal range: a pause, a call, or a bad clock. Ignore it.
        guard perWord > Self.range.lowerBound / 2, perWord < Self.range.upperBound * 2 else { return }
        let alpha = samples < 10 ? 0.3 : 0.1
        secondsPerWord = min(Self.range.upperBound, max(Self.range.lowerBound, secondsPerWord + alpha * (perWord - secondsPerWord)))
        samples += 1
    }

    public var estimate: EstimatedStoryDurations { EstimatedStoryDurations(secondsPerWord: secondsPerWord) }
}

/// The recording script: every story line with its voice-pack ID, one per line ("id<TAB>text").
public enum StoryScript {
    public static func export(_ files: [StoryRegionFile]) -> String {
        var rows: [(String, String)] = []
        for f in files {
            for s in f.stories {
                for (from, text) in (s.links ?? [:]) { rows.append((s.linkLineID(from: from), text)) }
                for v in [StoryVersion.long, .short] { rows += s.lines(v).map { ($0.id, $0.text) } }
            }
        }
        var seen = Set<String>()
        let lines = rows.sorted { $0.0 < $1.0 }.filter { seen.insert($0.0).inserted }
            .map { "\($0.0)\t\($0.1.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " "))" }
        return (["# id\ttext"] + lines).joined(separator: "\n") + "\n"
    }
}
