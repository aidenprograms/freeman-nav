import Foundation

// MARK: - Ids

/// The agencies with their own live-data handling. Everything else is `.other`.
public enum TransitFeed: Sendable, Equatable, Hashable {
    case mbta, cta, metra, pace, amtrak
    case other(String)

    public init(tag: String) {
        switch tag {
        case "us-ma-MBTA": self = .mbta
        case "us-il-CTA": self = .cta
        case "us-il-Metra": self = .metra
        case "us-il-Pace": self = .pace
        case "us-Amtrak": self = .amtrak
        default: self = .other(tag)
        }
    }
}

/// A Transitous trip id: "20261223_09:04_us-ma-MBTA_80151500" =
/// service date, scheduled start (can be past 24:00 for trips after midnight), feed tag, agency trip id.
public struct TransitTripID: Sendable, Hashable {
    public let raw: String
    /// YYYYMMDD, the agency's service day (a 00:30 train can belong to the day before).
    public let serviceDate: String
    public let startTime: String
    public let feedTag: String
    /// The agency's own GTFS trip_id.
    public let agencyTripID: String
    public var feed: TransitFeed { TransitFeed(tag: feedTag) }

    public init?(_ raw: String) {
        let parts = raw.split(separator: "_", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].count == 8, parts[0].allSatisfy(\.isNumber),
              parts[1].count == 5, parts[1].dropFirst(2).first == ":",
              !parts[2].isEmpty, !parts[3].isEmpty else { return nil }
        self.raw = raw
        serviceDate = String(parts[0]); startTime = String(parts[1])
        feedTag = String(parts[2]); agencyTripID = String(parts[3])
    }

    /// MBTA lists trains moving without passengers (NONREV-…) as trips. Nobody can board them.
    public var isNonRevenue: Bool { feed == .mbta && agencyTripID.hasPrefix("NONREV-") }
}

/// A Transitous stop id: "us-ma-MBTA_70077" = feed tag + the agency's stop_id.
public struct TransitStopID: Sendable, Hashable {
    public let raw: String
    public let feedTag: String
    public let agencyStopID: String

    public init?(_ raw: String) {
        guard let i = raw.firstIndex(of: "_"), i != raw.startIndex, raw.index(after: i) != raw.endIndex else { return nil }
        self.raw = raw
        feedTag = String(raw[..<i]); agencyStopID = String(raw[raw.index(after: i)...])
    }
}

// MARK: - Times

/// Where a live time came from. Each has its own "too old to call live" limit.
public enum LiveSource: String, Sendable, Equatable, CaseIterable {
    case transitous, mbta, metra, pace, cta
    /// Amtraker: an unofficial service; shown only where Transitous has no live time.
    case amtraker
    /// A regional agency's own GTFS-realtime feed (1.0.10), read directly by the phone.
    case agency

    /// Live data older than this is shown as Scheduled.
    public var maxAge: TimeInterval {
        switch self {
        case .transitous, .mbta, .cta: return 120
        case .metra: return 150
        case .pace, .agency: return 180
        case .amtraker: return 360
        }
    }

    public var isUnofficial: Bool { self == .amtraker }
}

/// One arrival or departure: always the schedule, plus a live time only when a source matched
/// this exact trip by id.
public struct TransitTime: Sendable, Equatable {
    public var scheduled: Date
    public var live: Date?
    public var source: LiveSource?
    /// When the live data was produced (the feed's own time where it gives one).
    public var updatedAt: Date?
    public var cancelled: Bool
    /// The stop is skipped on this trip.
    public var skipped: Bool

    public init(scheduled: Date, live: Date? = nil, source: LiveSource? = nil, updatedAt: Date? = nil, cancelled: Bool = false, skipped: Bool = false) {
        self.scheduled = scheduled; self.live = live; self.source = source; self.updatedAt = updatedAt
        self.cancelled = cancelled; self.skipped = skipped
    }

    /// Live only while the data is fresh. Old data never counts as live.
    public func isLive(at now: Date) -> Bool {
        guard live != nil, let source, let updatedAt else { return false }
        let age = now.timeIntervalSince(updatedAt)
        return age >= -60 && age <= source.maxAge
    }

    /// The time to show: live if fresh, else the schedule.
    public func shown(at now: Date) -> Date { isLive(at: now) ? live! : scheduled }

    public enum Label: String, Sendable { case live = "Live", scheduled = "Scheduled", cancelled = "Cancelled", skipped = "Stop skipped" }

    public func label(at now: Date) -> Label {
        if cancelled { return .cancelled }
        if skipped { return .skipped }
        return isLive(at: now) ? .live : .scheduled
    }

    /// Whole minutes late (+) or early (−), only when live.
    public func delayMinutes(at now: Date) -> Int? {
        guard isLive(at: now), let live else { return nil }
        return Int((live.timeIntervalSince(scheduled) / 60).rounded())
    }

    /// Replaces the live part. A fresher source wins; stale sources never overwrite fresh ones.
    mutating func setLive(_ t: Date, source: LiveSource, updatedAt: Date) {
        if let current = self.updatedAt, self.live != nil, current > updatedAt { return }
        live = t; self.source = source; self.updatedAt = updatedAt
    }
}

// MARK: - Trips

public enum TransitMode: String, Sendable, Equatable {
    case walk, bus, subway, tram, rail, ferry, coach, other

    init(motis: String) {
        switch motis {
        case "WALK": self = .walk
        case "BUS": self = .bus
        case "SUBWAY", "METRO": self = .subway
        case "TRAM", "CABLE_CAR", "FUNICULAR": self = .tram
        case "RAIL", "REGIONAL_RAIL", "REGIONAL_FAST_RAIL", "LONG_DISTANCE", "HIGHSPEED_RAIL", "NIGHT_RAIL", "SUBURBAN", "COMMUTER_RAIL": self = .rail
        case "FERRY": self = .ferry
        case "COACH": self = .coach
        default: self = .other
        }
    }

    public var isTransit: Bool { self != .walk }
}

public struct TransitStop: Sendable, Equatable {
    public var name: String
    public var coordinate: Coordinate
    public var stopID: TransitStopID?
    public var parentID: TransitStopID?
    /// IANA zone of the stop ("America/Chicago").
    public var timeZone: String?
    public var track: String?
}

public struct TransitStopEvent: Sendable, Equatable {
    public var stop: TransitStop
    public var arrival: TransitTime?
    public var departure: TransitTime?
}

public struct WalkStep: Sendable, Equatable {
    /// MOTIS relativeDirection: CONTINUE, LEFT, SLIGHTLY_RIGHT, …
    public var direction: String
    public var street: String
    public var meters: Double
}

public struct TransitAlert: Sendable, Equatable, Identifiable {
    public enum Severity: String, Sendable { case info, warning, severe }
    public var id: String
    public var header: String
    public var details: String?
    public var severity: Severity
    public var url: String?

    public init(id: String, header: String, details: String? = nil, severity: Severity, url: String? = nil) {
        self.id = id; self.header = header; self.details = details; self.severity = severity; self.url = url
    }
}

public struct TransitRoute: Sendable, Equatable {
    public var shortName: String?
    public var longName: String?
    /// "da291c" (hex, no #), when the agency gives one.
    public var color: String?
    public var textColor: String?
    public var agencyName: String?
    public var routeID: String?
    public var headsign: String?
    /// Train number for intercity and commuter rail ("392").
    public var tripShortName: String?

    /// What riders call it: "Red Line", "22", "BNSF", "Train 392".
    public var displayName: String {
        if let s = shortName, !s.isEmpty { return s }
        if let l = longName, !l.isEmpty { return l }
        if let n = tripShortName, !n.isEmpty { return "Train \(n)" }
        return agencyName ?? "Transit"
    }
}

public struct TransitLeg: Sendable, Equatable {
    public var mode: TransitMode
    public var from: TransitStop
    public var to: TransitStop
    public var departure: TransitTime
    public var arrival: TransitTime
    public var distance: Double?
    public var trip: TransitTripID?
    public var route: TransitRoute
    public var intermediateStops: [TransitStopEvent]
    public var steps: [WalkStep]
    public var path: [Coordinate]
    public var alerts: [TransitAlert]
    public var cancelled: Bool { departure.cancelled || arrival.cancelled }

    public var isTransit: Bool { mode.isTransit }
}

public struct TransitItinerary: Sendable, Equatable, Identifiable {
    public var id: String
    public var legs: [TransitLeg]
    public var transfers: Int
    /// When this plan was fetched; Transitous live times are this old.
    public var fetchedAt: Date

    public var departure: TransitTime { legs.first?.departure ?? TransitTime(scheduled: fetchedAt) }
    public var arrival: TransitTime { legs.last?.arrival ?? TransitTime(scheduled: fetchedAt) }
    public var transitLegs: [TransitLeg] { legs.filter(\.isTransit) }
    public var walkingSeconds: TimeInterval {
        legs.filter { !$0.isTransit }.reduce(0) { $0 + $1.arrival.scheduled.timeIntervalSince($1.departure.scheduled) }
    }
    public var hasCancelledLeg: Bool { legs.contains(where: \.cancelled) }

    /// When you reach the destination. If the last ride has a live arrival, the walk after it is added to
    /// that live time (same source and age), so the trip's arrival is Live only while that ride's is.
    public func expectedArrival(at now: Date) -> TransitTime {
        var t = arrival
        guard let last = legs.lastIndex(where: \.isTransit) else { return t }
        let ride = legs[last].arrival
        guard ride.isLive(at: now), let live = ride.live else { return t }
        t.live = live.addingTimeInterval(arrival.scheduled.timeIntervalSince(ride.scheduled))
        t.source = ride.source
        t.updatedAt = ride.updatedAt
        t.cancelled = t.cancelled || ride.cancelled
        return t
    }
}
