import Foundation

/// Adds live times to planned trips. The one rule everywhere: a live time is attached only when
/// the source names this exact trip (by trip id, or for Amtrak by train number plus its scheduled
/// time at your stop). Anything else stays Scheduled.
public enum LiveOverlay {

    // MARK: Transitous stop times (the refresh for an open trip)

    /// Updates legs from a Transitous departures/arrivals answer at one of their stops.
    public static func apply(stopTimes: [TransitDeparture], to it: inout TransitItinerary) {
        for i in it.legs.indices where it.legs[i].isTransit {
            guard let trip = it.legs[i].trip else { continue }
            for d in stopTimes where d.trip == trip {
                if d.stop.stopID == it.legs[i].from.stopID { merge(d.time, into: &it.legs[i].departure) }
                if d.stop.stopID == it.legs[i].to.stopID { merge(d.time, into: &it.legs[i].arrival) }
            }
        }
    }

    static func merge(_ src: TransitTime, into dst: inout TransitTime) {
        guard src.scheduled == dst.scheduled else { return } // same trip, different visit (loop routes)
        if src.cancelled { dst.cancelled = true }
        if src.skipped { dst.skipped = true }
        if let live = src.live, let s = src.source, let u = src.updatedAt { dst.setLive(live, source: s, updatedAt: u) }
    }

    // MARK: MBTA V3 (through our Worker): fills gaps, adds track numbers, cancellations

    public static func apply(mbta report: WorkerReport, receivedAt: Date, to it: inout TransitItinerary) {
        let updated = receivedAt.addingTimeInterval(-Double(report.ageSec))
        for i in it.legs.indices where it.legs[i].isTransit {
            guard let trip = it.legs[i].trip, trip.feed == .mbta,
                  let live = report.trips?.first(where: { $0.tripId == trip.agencyTripID }) else { continue }
            if live.cancelled { it.legs[i].departure.cancelled = true; it.legs[i].arrival.cancelled = true; continue }
            if let e = event(in: live, at: it.legs[i].from) {
                if e.skipped { it.legs[i].departure.skipped = true }
                if let dep = e.dep, it.legs[i].departure.live == nil || !it.legs[i].departure.isLive(at: receivedAt) {
                    it.legs[i].departure.setLive(Date(timeIntervalSince1970: dep), source: .mbta, updatedAt: updated)
                }
                if let track = e.track, !track.isEmpty { it.legs[i].from.track = track }
            }
            if let e = event(in: live, at: it.legs[i].to) {
                if e.skipped { it.legs[i].arrival.skipped = true }
                if let arr = e.arr ?? e.dep, it.legs[i].arrival.live == nil || !it.legs[i].arrival.isLive(at: receivedAt) {
                    it.legs[i].arrival.setLive(Date(timeIntervalSince1970: arr), source: .mbta, updatedAt: updated)
                }
            }
        }
    }

    /// MBTA predictions name the exact platform ("NEC-2287-03" for track 3 at South Station);
    /// the plan may name the station's generic stop ("NEC-2287"). Either contains the other.
    static func event(in trip: WorkerReport.Trip, at stop: TransitStop) -> WorkerReport.StopEvent? {
        guard let id = stop.stopID?.agencyStopID else { return nil }
        let parent = stop.parentID?.agencyStopID
        return trip.stops.first { $0.stopId == id }
            ?? trip.stops.first { $0.stopId.hasPrefix(id + "-") || id.hasPrefix($0.stopId + "-") }
            ?? parent.flatMap { p in trip.stops.first { $0.stopId == p } }
    }

    // MARK: GTFS-realtime feeds (Pace direct, Metra through our Worker)

    public static func apply(feed: RealtimeFeed, source: LiveSource, receivedAt: Date, to it: inout TransitItinerary) {
        apply(feed: feed, source: source, wantFeed: source == .pace ? .pace : .metra, receivedAt: receivedAt, to: &it)
    }

    /// A regional agency's feed: touches only that agency's legs (feed tag "rg-<agency>").
    public static func apply(feed: RealtimeFeed, agencyTag: String, receivedAt: Date, to it: inout TransitItinerary) {
        apply(feed: feed, source: .agency, wantFeed: .other(agencyTag), receivedAt: receivedAt, to: &it)
    }

    private static func apply(feed: RealtimeFeed, source: LiveSource, wantFeed: TransitFeed, receivedAt: Date, to it: inout TransitItinerary) {
        // The feed's own time; if missing, when we got it. Never newer than when we got it.
        let updated = min(feed.timestamp ?? receivedAt, receivedAt)
        var byID: [String: RealtimeTrip] = [:]
        for t in feed.trips { byID[t.tripID] = t }
        for i in it.legs.indices where it.legs[i].isTransit {
            guard let trip = it.legs[i].trip, trip.feed == wantFeed, let rt = byID[trip.agencyTripID] else { continue }
            if let d = rt.startDate, d != trip.serviceDate { continue } // same trip id, another day
            if rt.cancelled { it.legs[i].departure.cancelled = true; it.legs[i].arrival.cancelled = true; continue }
            if let s = rt.stops.first(where: { $0.stopID == it.legs[i].from.stopID?.agencyStopID }) {
                if s.skipped { it.legs[i].departure.skipped = true }
                if let t = s.departure ?? s.arrival ?? delayed(it.legs[i].departure.scheduled, s.departureDelay ?? s.arrivalDelay) {
                    it.legs[i].departure.setLive(t, source: source, updatedAt: updated)
                }
            }
            if let s = rt.stops.first(where: { $0.stopID == it.legs[i].to.stopID?.agencyStopID }) {
                if s.skipped { it.legs[i].arrival.skipped = true }
                if let t = s.arrival ?? s.departure ?? delayed(it.legs[i].arrival.scheduled, s.arrivalDelay ?? s.departureDelay) {
                    it.legs[i].arrival.setLive(t, source: source, updatedAt: updated)
                }
            }
        }
    }

    private static func delayed(_ d: Date, _ delay: Int?) -> Date? { delay.map { d.addingTimeInterval(Double($0)) } }

    // MARK: Amtraker (unofficial), only where Transitous has no live time

    public static func apply(amtraker trains: [AmtrakerTrain], receivedAt: Date, to it: inout TransitItinerary) {
        for i in it.legs.indices where it.legs[i].isTransit {
            let leg = it.legs[i]
            guard leg.trip?.feed == .amtrak, let number = leg.route.tripShortName,
                  !leg.departure.isLive(at: receivedAt), let from = leg.from.stopID?.agencyStopID,
                  let to = leg.to.stopID?.agencyStopID else { continue }
            // Train number plus the scheduled departure at your station: the same train on the same day.
            guard let train = trains.first(where: { t in
                t.number == number && t.stations.contains { $0.code == from && $0.scheduledDeparture.map { abs($0.timeIntervalSince(leg.departure.scheduled)) < 60 } == true }
            }) else { continue }
            if train.cancelled { it.legs[i].departure.cancelled = true; it.legs[i].arrival.cancelled = true; continue }
            guard train.active else { continue } // before departure Amtraker only repeats the schedule
            let updated = min(train.updatedAt ?? receivedAt, receivedAt)
            if let s = train.stations.first(where: { $0.code == from }) {
                if s.cancelled { it.legs[i].departure.skipped = true }
                if let d = s.departure { it.legs[i].departure.setLive(d, source: .amtraker, updatedAt: updated) }
                if let p = s.platform, !p.isEmpty { it.legs[i].from.track = p }
            }
            if let s = train.stations.first(where: { $0.code == to }) {
                if s.cancelled { it.legs[i].arrival.skipped = true }
                if let a = s.arrival { it.legs[i].arrival.setLive(a, source: .amtraker, updatedAt: updated) }
            }
        }
    }
}

// MARK: - Our Worker's JSON (MBTA, CTA)

public struct WorkerReport: Decodable, Sendable, Equatable {
    public struct StopEvent: Decodable, Sendable, Equatable {
        public let stopId: String
        public let arr: Double?
        public let dep: Double?
        public let skipped: Bool
        public let estimated: Bool
        public let track: String?
    }
    public struct Trip: Decodable, Sendable, Equatable {
        public let tripId: String
        public let cancelled: Bool
        public let stops: [StopEvent]
    }
    public struct Departure: Decodable, Sendable, Equatable {
        public let tripId: String?
        public let run: String?
        public let route: String
        public let headsign: String?
        public let stopId: String
        public let time: Double
        public let live: Bool
        public let delayed: Bool
        public let cancelled: Bool
        public let track: String?
    }
    public struct Alert: Decodable, Sendable, Equatable {
        public let id: String
        public let header: String
        public let description: String?
        public let severity: String
        public let routes: [String]
        public let stops: [String]
        public let url: String?
    }
    public let agency: String
    public let source: String
    public let fetchedAt: Double
    public let ageSec: Int
    public let feedTime: Double?
    public let stale: Bool
    public let trips: [Trip]?
    public let departures: [Departure]?
    public let alerts: [Alert]?

    public static func decode(_ data: Data) throws -> WorkerReport { try JSONDecoder().decode(WorkerReport.self, from: data) }
}

/// A live departure on a stop board (CTA trains and buses, which can't be matched to planned trips).
public struct BoardDeparture: Sendable, Equatable {
    public var route: String
    public var headsign: String?
    public var time: Date
    public var live: Bool
    public var delayed: Bool
    public var cancelled: Bool
    public var updatedAt: Date

    /// Fresh and from a real prediction.
    public func isLive(at now: Date) -> Bool {
        let age = now.timeIntervalSince(updatedAt)
        return live && !cancelled && age >= -60 && age <= LiveSource.cta.maxAge
    }
}

public enum StopBoard {
    /// CTA departures for one leg's route at its boarding stop, soonest first, departed ones dropped.
    /// CTA routes: train codes ("Blue", "Brn") and bus numbers ("22") match GTFS route ids.
    public static func departures(_ report: WorkerReport, receivedAt: Date, route: String?, now: Date) -> [BoardDeparture] {
        let updated = receivedAt.addingTimeInterval(-Double(report.ageSec))
        return (report.departures ?? [])
            .filter { route == nil || $0.route.caseInsensitiveCompare(route!) == .orderedSame }
            .map { BoardDeparture(route: $0.route, headsign: $0.headsign, time: Date(timeIntervalSince1970: $0.time), live: $0.live,
                                  delayed: $0.delayed, cancelled: $0.cancelled, updatedAt: updated) }
            .filter { $0.time.timeIntervalSince(now) > -30 }
            .sorted { $0.time < $1.time }
    }

    /// The CTA route code for a leg: "us-il-CTA_Blue" -> "Blue", bus "22" -> "22".
    public static func ctaRoute(for leg: TransitLeg) -> String? {
        if let id = leg.route.routeID, let r = TransitStopID(id) { return r.agencyStopID }
        return leg.route.shortName
    }
}

extension TransitAlert {
    /// An MBTA alert from our Worker. Unknown severity words count as info.
    public init(mbta a: WorkerReport.Alert) {
        self.init(id: "mbta-\(a.id)", header: a.header, details: a.description,
                  severity: Severity(rawValue: a.severity) ?? .info, url: a.url)
    }
}

// MARK: - Amtraker v3

public struct AmtrakerTrain: Sendable, Equatable {
    public struct Station: Sendable, Equatable {
        public var code: String
        public var scheduledArrival: Date?
        public var scheduledDeparture: Date?
        public var arrival: Date?
        public var departure: Date?
        public var platform: String?
        public var cancelled: Bool
    }
    public var number: String
    public var id: String
    public var active: Bool
    public var cancelled: Bool
    public var updatedAt: Date?
    public var stations: [Station]

    /// /v3/trains/{number}: { "392": [ … ] }, or [] when no such train is running.
    public static func decode(_ data: Data) throws -> [AmtrakerTrain] {
        let any = try JSONSerialization.jsonObject(with: data)
        if let a = any as? [Any], a.isEmpty { return [] }
        guard let dict = any as? [String: Any] else { throw TransitousDecoder.DecodeError.badJSON("Amtraker: not an object") }
        var out: [AmtrakerTrain] = []
        for (_, v) in dict {
            for t in (v as? [[String: Any]]) ?? [] {
                let state = t["trainState"] as? String ?? ""
                let stations = ((t["stations"] as? [[String: Any]]) ?? []).map { s in
                    Station(code: s["code"] as? String ?? "",
                            scheduledArrival: (s["schArr"] as? String).flatMap(ISODate.parse),
                            scheduledDeparture: (s["schDep"] as? String).flatMap(ISODate.parse),
                            arrival: (s["arr"] as? String).flatMap(ISODate.parse),
                            departure: (s["dep"] as? String).flatMap(ISODate.parse),
                            platform: s["platform"] as? String,
                            cancelled: (s["status"] as? String ?? "").localizedCaseInsensitiveContains("cancel"))
                }
                out.append(AmtrakerTrain(number: (t["trainNum"] as? String) ?? "", id: (t["trainID"] as? String) ?? "",
                                         active: state == "Active", cancelled: state.localizedCaseInsensitiveContains("cancel"),
                                         updatedAt: (t["updatedAt"] as? String).flatMap(ISODate.parse), stations: stations))
            }
        }
        return out
    }
}

// MARK: - CTA customer alerts (public, no key)

public enum CTAAlerts {
    public static func decode(_ data: Data) throws -> [TransitAlert] {
        guard let root = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["CTAAlerts"] as? [String: Any] else {
            throw TransitousDecoder.DecodeError.badJSON("CTA alerts")
        }
        let list: [[String: Any]] = (root["Alert"] as? [[String: Any]]) ?? ((root["Alert"] as? [String: Any]).map { [$0] } ?? [])
        return list.map { a in
            let score = Int(a["SeverityScore"] as? String ?? "") ?? 0
            let major = (a["MajorAlert"] as? String) == "1"
            let url = (a["AlertURL"] as? [String: Any])?["#cdata-section"] as? String
            return TransitAlert(id: "cta-\(a["AlertId"] as? String ?? UUID().uuidString)", header: a["Headline"] as? String ?? "",
                                details: a["ShortDescription"] as? String,
                                severity: major || score >= 60 ? .severe : score >= 30 ? .warning : .info, url: url)
        }
    }
}

// MARK: - Transfers

public enum TransferWarning: Sendable, Equatable {
    /// The next vehicle is cancelled.
    case cancelled(legIndex: Int)
    /// You arrive after it leaves (live times make it impossible).
    case missed(legIndex: Int, shortBySeconds: Int)
    /// Under 2 minutes to make it, counting the walk.
    case tight(legIndex: Int, spareSeconds: Int)
}

public enum TransferCheck {
    /// Looks at each change between vehicles using the best known times. Only warns when a live
    /// time is involved: the plan itself always fits on paper.
    public static func warnings(_ it: TransitItinerary, now: Date) -> [TransferWarning] {
        var out: [TransferWarning] = []
        let transit = it.legs.indices.filter { it.legs[$0].isTransit }
        for (a, b) in zip(transit, transit.dropFirst()) {
            let prev = it.legs[a], next = it.legs[b]
            if next.cancelled { out.append(.cancelled(legIndex: b)); continue }
            guard prev.arrival.isLive(at: now) || next.departure.isLive(at: now) else { continue }
            // The planned walk between them, at least a minute when stops differ.
            var walk: TimeInterval = 0
            for k in (a + 1)..<b { walk += it.legs[k].arrival.scheduled.timeIntervalSince(it.legs[k].departure.scheduled) }
            if walk == 0, prev.to.stopID != next.from.stopID { walk = 60 }
            let spare = next.departure.shown(at: now).timeIntervalSince(prev.arrival.shown(at: now)) - walk
            if spare < 0 { out.append(.missed(legIndex: b, shortBySeconds: Int(-spare))) }
            else if spare < 120 { out.append(.tight(legIndex: b, spareSeconds: Int(spare))) }
        }
        return out
    }
}

// MARK: - Showing times

public enum TransitClock {
    /// "5:54 PM", or "5:54 PM CT" when the stop's zone differs from the phone's. Adds the weekday
    /// when the time falls on another day than `reference` (trips after midnight, overnight trains).
    public static func format(_ date: Date, zone: String?, deviceZone: TimeZone, reference: Date? = nil) -> String {
        let tz = zone.flatMap(TimeZone.init(identifier:)) ?? deviceZone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.hour, .minute, .weekday], from: date)
        let h = c.hour ?? 0, m = c.minute ?? 0
        var s = "\(h % 12 == 0 ? 12 : h % 12):\(m < 10 ? "0" : "")\(m) \(h < 12 ? "AM" : "PM")"
        if let reference, !cal.isDate(date, inSameDayAs: reference) {
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            s = "\(names[((c.weekday ?? 1) - 1) % 7]) " + s
        }
        if tz.secondsFromGMT(for: date) != deviceZone.secondsFromGMT(for: date) { s += " " + shortZone(tz, at: date) }
        return s
    }

    static func shortZone(_ tz: TimeZone, at date: Date) -> String {
        switch tz.identifier {
        case "America/New_York", "America/Detroit", "America/Indiana/Indianapolis": return "ET"
        case "America/Chicago", "America/Indiana/Knox", "America/Menominee": return "CT"
        case "America/Denver", "America/Boise", "America/Phoenix": return "MT"
        case "America/Los_Angeles": return "PT"
        default: return tz.abbreviation(for: date) ?? tz.identifier
        }
    }

    /// "Now", "4 min", "1 h 05 min", or "Departed".
    public static func countdown(to date: Date, now: Date) -> String {
        let s = date.timeIntervalSince(now)
        if s < -30 { return "Departed" }
        if s <= 30 { return "Now" }
        let m = Int((s / 60).rounded())
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60 < 10 ? "0" : "")\(m % 60) min"
    }
}
