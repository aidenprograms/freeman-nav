import Foundation

/// manifest.json of a voicepack.zip. Format: voice/VOICEPACK_FORMAT.md.
public struct VoicePackManifest: Codable, Sendable, Equatable {
    public static let supportedFormat = 1

    public struct Clip: Codable, Sendable, Equatable {
        public var file: String
        /// Seconds.
        public var duration: Double
        public init(file: String, duration: Double) { self.file = file; self.duration = duration }
    }

    public var format: Int
    public var name: String?
    /// Phrase key (PhraseToken.key) -> clip.
    public var clips: [String: Clip]

    public init(format: Int, name: String? = nil, clips: [String: Clip]) {
        self.format = format; self.name = name; self.clips = clips
    }

    /// Reasons this pack must not be used. Empty = fine. (Missing phrases are allowed; see `missingFixed`.)
    public var problems: [String] {
        guard format == Self.supportedFormat else { return ["Unsupported pack format \(format); this app reads format \(Self.supportedFormat)."] }
        if clips.isEmpty { return ["The pack has no clips."] }
        var out: [String] = []
        var owner: [String: String] = [:]
        for (key, c) in clips.sorted(by: { $0.key < $1.key }) {
            if c.file.isEmpty { out.append("\(key) has no file.") }
            if !(c.duration > 0 && c.duration <= 30) { out.append("\(key) has an impossible duration.") }
            // Two phrases sharing one recording could mean "left" plays for "right".
            if let other = owner.updateValue(key, forKey: c.file) { out.append("\(other) and \(key) use the same file.") }
        }
        return out
    }

    public var missingFixed: [PhraseToken] { PhraseBank.allFixedTokens.filter { clips[$0.key] == nil } }
    public var streetCount: Int { clips.keys.reduce(0) { $0 + ($1.hasPrefix("street:") ? 1 : 0) } }

    /// The parts to play for an utterance, or nil if the iPhone voice must say the whole sentence.
    /// A street without a clip is said by the iPhone voice, or left out together with its "onto"/"toward".
    public func plan(for u: Utterance, streets: StreetNameVoice = .iPhoneVoice) -> VoicePlan? {
        var kept: [PhraseToken] = [], dropped: [String] = []
        for t in u.tokens where !t.text.isEmpty {
            if case .street(let name) = t, clips[t.key] == nil, streets == .leaveOut {
                dropped.append(name)
                if case .connector(let c)? = kept.last, c != "then" { kept.removeLast() }
            } else {
                kept.append(t)
            }
        }
        var parts: [VoicePlan.Part] = []
        for t in kept {
            if let c = clips[t.key] { parts.append(.clip(c)) }
            else if case .street = t { parts.append(.spoken(t.text)) }
            else if case .place = t { parts.append(.spoken(t.text)) }
            else { return nil }
        }
        guard !parts.isEmpty else { return nil }
        return VoicePlan(keys: kept.map(\.key), parts: parts, droppedStreets: dropped)
    }
}

/// Who says a street name that has no clip in the pack.
public enum StreetNameVoice: String, Sendable, CaseIterable {
    case iPhoneVoice, leaveOut
}

public struct VoicePlan: Sendable, Equatable {
    /// Silence between parts, in seconds.
    public static let gap = 0.06

    public enum Part: Sendable, Equatable {
        case clip(VoicePackManifest.Clip)
        /// Said by the iPhone voice: a street name the pack has no clip for.
        case spoken(String)

        public var estimatedDuration: Double {
            switch self {
            case .clip(let c): return c.duration
            case .spoken(let text):
                let words = text.split(whereSeparator: { $0 == " " }).count
                return 0.25 + Double(words) * DefaultDurationEstimator().secondsPerWord
            }
        }
    }

    public var keys: [String]
    public var parts: [Part]
    public var droppedStreets: [String]

    public var clips: [VoicePackManifest.Clip] { parts.compactMap { if case .clip(let c) = $0 { return c } else { return nil } } }
    public var duration: Double { parts.reduce(0) { $0 + $1.estimatedDuration } + Self.gap * Double(max(0, parts.count - 1)) }
}

/// Announcement timing from the pack's real clip lengths; estimates only what the iPhone voice will say.
public struct VoicePackDurationEstimator: ClipDurationEstimating {
    public var manifest: VoicePackManifest
    public var streets: StreetNameVoice
    public var fallback = DefaultDurationEstimator()
    public init(manifest: VoicePackManifest, streets: StreetNameVoice = .iPhoneVoice) { self.manifest = manifest; self.streets = streets }

    public func duration(of u: Utterance) -> Double {
        manifest.plan(for: u, streets: streets)?.duration ?? fallback.duration(of: u)
    }
}
