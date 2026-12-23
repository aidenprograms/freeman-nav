import Foundation

/// What has been heard, kept only on the phone. Pure value; the app saves it as JSON.
public struct StoryMemory: Codable, Sendable, Equatable {
    public enum Rating: String, Codable, Sendable { case loved, never }

    public struct Trip: Codable, Sendable, Equatable {
        public var date: Double                 // unix seconds
        public var cells: [String]              // route signature (about 5 km grid cells)
        public var heard: [String]              // story ids in order
        public init(date: Double, cells: [String], heard: [String]) { self.date = date; self.cells = cells; self.heard = heard }
    }

    /// story id -> unix times heard (most recent last)
    public var heard: [String: [Double]] = [:]
    public var ratings: [String: Rating] = [:]
    public var trips: [Trip] = []

    public init() {}

    public mutating func markHeard(_ id: String, at t: Double) { heard[id, default: []].append(t) }
    public func lastHeard(_ id: String) -> Double? { heard[id]?.last }
    public mutating func clear() { self = StoryMemory() }

    /// About 5 km cells along a route, for "do I drive this road often".
    public static func signature(of line: Polyline) -> [String] {
        var cells: [String] = []
        var seen = Set<String>()
        var d = 0.0
        while d <= line.length {
            let c = line.coordinate(at: d)
            let key = "\(Int((c.lat * 20).rounded(.down))):\(Int((c.lon * 20).rounded(.down)))"
            if seen.insert(key).inserted { cells.append(key) }
            d += 1000
        }
        return cells
    }

    /// Earlier trips in the last 60 days that share most of this route.
    public func similarTrips(to cells: [String], now: Double) -> Int {
        let mine = Set(cells)
        guard !mine.isEmpty else { return 0 }
        return trips.filter { t in
            guard now - t.date < 60 * 86400 else { return false }
            let other = Set(t.cells)
            let shared = Double(mine.intersection(other).count)
            return shared / Double(max(mine.count, other.count)) >= 0.6
        }.count
    }

    public mutating func recordTrip(cells: [String], heard ids: [String], at t: Double) {
        trips.append(Trip(date: t, cells: cells, heard: ids))
        if trips.count > 200 { trips.removeFirst(trips.count - 200) }
    }
}
