import Foundation

/// Why the narrator is quiet right now.
public enum StoryQuiet: String, Sendable, Codable {
    case off, edge, directionSoon, nearManeuver, offRoute, gap, nothingNearby, speaking, budget
    /// The user tapped Quiet for this trip.
    case quietTrip
    case onCall, noSignal, noDownload, parked

    /// Shown in Settings and written to the debug log.
    public var plainWords: String {
        switch self {
        case .off: return "Stories are off."
        case .edge: return "The trip is just starting or nearly over."
        case .directionSoon: return "Waiting for a turn. There isn't time for a story before the next direction."
        case .nearManeuver: return "Waiting for a turn. He stays quiet around exits, merges and tricky spots."
        case .offRoute: return "Finding the way again. Directions come first."
        case .gap: return "Taking a breath between stories."
        case .nothingNearby: return "Nothing nearby that he hasn't told you lately."
        case .speaking: return "He's talking now."
        case .budget: return "You drive this road often, so he's spacing the stories out."
        case .quietTrip: return "You asked for quiet on this trip."
        case .onCall: return "You're on a call."
        case .noSignal: return "No signal, and no saved stories for this spot."
        case .noDownload: return "Still downloading stories for this area."
        case .parked: return "Just Ride stopped because you haven't moved for 10 minutes."
        }
    }
}

/// The last few things the narrator decided, for "Why is it quiet?". A reason is listed once until it changes.
public struct StoryDecisionLog: Sendable, Equatable, Codable {
    public struct Entry: Sendable, Equatable, Codable, Identifiable {
        public var time: Double
        public var text: String
        public var id: String { "\(time) \(text)" }
        public init(time: Double, text: String) { self.time = time; self.text = text }
    }
    /// Newest first.
    public private(set) var entries: [Entry] = []
    private var last = ""
    public init() {}

    /// Returns true when this is news (so the caller can write it to the debug log).
    @discardableResult
    public mutating func note(_ text: String, at time: Double) -> Bool {
        guard text != last else { return false }
        last = text
        entries.insert(Entry(time: time, text: text), at: 0)
        if entries.count > 5 { entries.removeLast(entries.count - 5) }
        return true
    }
}

/// What a ride hands to the next one, so switching between Just Ride and a route never repeats a story.
public struct StoryCarry: Sendable {
    public var memory: StoryMemory
    public var heard: [String]
    public var lastEnd: Double?
    public var lastID: String?
    public init(memory: StoryMemory, heard: [String], lastEnd: Double? = nil, lastID: String? = nil) {
        self.memory = memory; self.heard = heard; self.lastEnd = lastEnd; self.lastID = lastID
    }
}

/// The repeat rule: new stories first; one heard before may come back after 14 days when nothing new is nearby.
public enum StoryRepeat {
    public static let after = 14 * 86400.0
    static func allowed<T>(_ list: [T], id: (T) -> String, memory: StoryMemory, now: Double) -> [T] {
        let fresh = list.filter { memory.lastHeard(id($0)) == nil }
        if !fresh.isEmpty { return fresh }
        return list.filter { now - (memory.lastHeard(id($0)) ?? now) >= after }
    }
}
