import Foundation

/// What on-device speech recognition heard in a direction clip.
public enum SideCheck: Codable, Sendable, Equatable {
    case ok
    /// It heard a side the phrase doesn't have ("right" in "turn left"). Blocks the pack.
    case wrongSide(heard: String)
    /// It didn't hear the phrase's side. A warning: the user's own listening decides.
    case sideNotHeard(heard: String)
    /// Recognition isn't allowed or can't run on this phone. The user's listening decides.
    case unavailable

    public static func evaluate(expected: String, heard: String) -> SideCheck {
        func sides(_ s: String) -> Set<String> {
            Set(s.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)).intersection(["left", "right"])
        }
        let want = sides(expected), got = sides(heard)
        if !got.subtracting(want).isEmpty { return .wrongSide(heard: heard) }
        if !want.isSubset(of: got) { return .sideNotHeard(heard: heard) }
        return .ok
    }
}

public struct RecordedTake: Codable, Sendable, Equatable {
    /// New for every take, so a confirmation never carries over to a re-recording.
    public var id: String
    public var file: String
    public var seconds: Double
    public var warnings: [TakeWarning]
    public var sideCheck: SideCheck?
    public var confirmed: Bool

    public init(id: String = UUID().uuidString, file: String, seconds: Double, warnings: [TakeWarning]) {
        self.id = id; self.file = file; self.seconds = seconds; self.warnings = warnings; sideCheck = nil; confirmed = false
    }
}

/// The phrases to record, in order, and how far along the user is. Saved after every take.
public struct RecordingProgress: Codable, Sendable, Equatable {
    public var takes: [String: RecordedTake] = [:]
    /// Speed clips up 12% with the pitch kept, as the computer-built packs are.
    public var speedUp = true

    public init() {}

    /// Directions first, while the voice is fresh; then distances, system lines, connectors, letters, numbers.
    public static let order: [PhraseToken] = {
        let all = PhraseBank.allFixedTokens
        func rank(_ t: PhraseToken) -> Int {
            switch t {
            case .maneuver: return 0
            case .distance: return 1
            case .system: return 2
            case .connector: return 3
            case .letter: return 4
            case .number: return 5
            case .street, .place: return 6
            }
        }
        return all.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }()

    /// Every phrase that says left, right, keep or exit. Each must be heard and confirmed before the pack is used.
    public static let sideKeys: [String] = order.filter { t in
        let words = Set(t.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return !words.isDisjoint(with: ["left", "right", "keep", "exit"])
    }.map(\.key)

    public var recordedCount: Int { Self.order.filter { takes[$0.key] != nil }.count }
    public var nextKey: String? { Self.order.first { takes[$0.key] == nil }?.key }
    public var isComplete: Bool { nextKey == nil }

    public mutating func record(_ key: String, _ take: RecordedTake) { takes[key] = take }

    /// Applies only to the take that was played; a newer take needs its own confirmation.
    public mutating func confirm(_ key: String, takeId: String) {
        if takes[key]?.id == takeId { takes[key]?.confirmed = true }
    }

    public mutating func setSideCheck(_ key: String, takeId: String, _ check: SideCheck) {
        if takes[key]?.id == takeId { takes[key]?.sideCheck = check }
    }

    /// Why the pack can't be built yet. Empty means it can.
    public var blockers: [String] {
        var out: [String] = []
        if !isComplete { out.append("\(Self.order.count - recordedCount) phrases still to record.") }
        for key in Self.sideKeys {
            guard let t = takes[key] else { continue }
            let text = Self.order.first { $0.key == key }?.text ?? key
            switch t.sideCheck {
            case .wrongSide(let heard)?: out.append("“\(text)” sounded like “\(heard)”. Re-record it.")
            case nil: out.append("“\(text)” hasn't been checked by speech recognition yet.")
            default: break
            }
            if !t.confirmed { out.append("“\(text)” needs your confirmation.") }
        }
        return out
    }
}
