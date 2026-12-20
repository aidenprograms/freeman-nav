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

    /// The clips to play for an utterance, or nil if the iPhone voice must say the whole sentence.
    /// A street without a clip is left out together with its "onto"/"toward", so voices never mix.
    public func plan(for u: Utterance) -> VoicePlan? {
        var kept: [PhraseToken] = [], dropped: [String] = []
        for t in u.tokens where !t.text.isEmpty {
            if case .street(let name) = t, clips[t.key] == nil {
                dropped.append(name)
                if case .connector(let c)? = kept.last, c != "then" { kept.removeLast() }
            } else {
                kept.append(t)
            }
        }
        let found = kept.compactMap { clips[$0.key] }
        guard !kept.isEmpty, found.count == kept.count else { return nil }
        return VoicePlan(keys: kept.map(\.key), clips: found, droppedStreets: dropped)
    }
}

public struct VoicePlan: Sendable, Equatable {
    /// Silence between clips, in seconds.
    public static let gap = 0.06

    public var keys: [String]
    public var clips: [VoicePackManifest.Clip]
    public var droppedStreets: [String]

    public var duration: Double { clips.reduce(0) { $0 + $1.duration } + Self.gap * Double(max(0, clips.count - 1)) }
}

/// Announcement timing from the pack's real clip lengths; estimates only what the iPhone voice will say.
public struct VoicePackDurationEstimator: ClipDurationEstimating {
    public var manifest: VoicePackManifest
    public var fallback = DefaultDurationEstimator()
    public init(manifest: VoicePackManifest) { self.manifest = manifest }

    public func duration(of u: Utterance) -> Double {
        manifest.plan(for: u)?.duration ?? fallback.duration(of: u)
    }
}
