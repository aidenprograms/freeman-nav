import Foundation

/// Schedules for the agencies Transitous is missing, from the static files built weekly by
/// tools/build_regional_transit.py: an agency index plus one file per stop.
///
/// Times are GTFS service-day times: seconds after "noon minus 12 hours" on the service date, in the
/// agency's time zone. A 25:10 trip belongs to the day before. Trip ids look like Transitous's
/// ("YYYYMMDD_HH:MM_rg-<agency>_<trip_id>"), so live matching by trip id and service date works the same way.

// MARK: - Files

public struct RegionalIndex: Sendable, Equatable {
    public struct Stop: Sendable, Equatable {
        public var key: String
        public var name: String
        public var coordinate: Coordinate
        public var stopID: String
    }
    public struct Route: Sendable, Equatable {
        public var shortName: String
        public var longName: String
        public var color: String
        public var textColor: String
        public var type: Int
    }
    public struct Service: Sendable, Equatable {
        /// Monday first: "1111100" = weekdays.
        public var days: String
        public var start: String
        public var end: String
        public var added: Set<String>
        public var removed: Set<String>
    }

    public var id: String
    public var name: String
    public var short: String
    public var timeZone: String
    public var credit: String?
    public var live: String?
    /// "live", "test", "scheduled" or "none". Only "live" is ever shown as Live.
    public var liveStatus: String
    public var start: String
    public var end: String
    public var stops: [Stop]
    public var routes: [String: Route]
    public var services: [String: Service]

    public var feedTag: String { "rg-\(id)" }

    public static func decode(_ data: Data) throws -> RegionalIndex {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, let tz = o["tz"] as? String,
              let stops = o["stops"] as? [[Any]], let routes = o["routes"] as? [String: [Any]],
              let services = o["services"] as? [String: [Any]] else { throw RegionalError.badIndex }
        return RegionalIndex(
            id: id, name: o["name"] as? String ?? id, short: o["short"] as? String ?? id, timeZone: tz,
            credit: o["credit"] as? String, live: o["live"] as? String, liveStatus: o["liveStatus"] as? String ?? "none",
            start: o["start"] as? String ?? "", end: o["end"] as? String ?? "",
            stops: stops.compactMap { s in
                guard s.count >= 5, let k = s[0] as? String, let n = s[1] as? String, let lat = s[2] as? Double, let lon = s[3] as? Double,
                      let sid = s[4] as? String else { return nil }
                return Stop(key: k, name: n, coordinate: Coordinate(lat: lat, lon: lon), stopID: sid)
            },
            routes: routes.compactMapValues { r in
                guard r.count >= 5 else { return nil }
                return Route(shortName: r[0] as? String ?? "", longName: r[1] as? String ?? "", color: r[2] as? String ?? "",
                             textColor: r[3] as? String ?? "", type: r[4] as? Int ?? 3)
            },
            services: services.compactMapValues { s in
                guard s.count >= 5, let d = s[0] as? String, d.count == 7, let a = s[1] as? String, let b = s[2] as? String else { return nil }
                return Service(days: d, start: a, end: b, added: Set(s[3] as? [String] ?? []), removed: Set(s[4] as? [String] ?? []))
            })
    }
}

/// One trip stopping at one stop.
public struct RegionalStopEvent: Sendable, Equatable {
    public var tripID: String
    public var routeID: String
    public var headsign: String?
    public var serviceID: String
    public var arrival: Int
    public var departure: Int
    public var sequence: Int
    public var canBoard: Bool
    public var canAlight: Bool

    public static func decodeFile(_ data: Data) throws -> [RegionalStopEvent] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let d = o["d"] as? [[Any]] else {
            throw RegionalError.badStopFile
        }
        return d.compactMap { e in
            guard e.count >= 8, let t = e[0] as? String, let r = e[1] as? String, let s = e[3] as? String,
                  let a = e[4] as? Int, let dep = e[5] as? Int, let seq = e[6] as? Int, let f = e[7] as? Int else { return nil }
            return RegionalStopEvent(tripID: t, routeID: r, headsign: e[2] as? String, serviceID: s, arrival: a, departure: dep,
                                     sequence: seq, canBoard: f & 1 == 0, canAlight: f & 2 == 0)
        }
    }
}

public enum RegionalError: Error, Equatable { case badIndex, badStopFile, badTimeZone }

// MARK: - Calendar

public enum RegionalSchedule {
    /// Does this service run on this service date (YYYYMMDD)? Removed dates win over everything.
    public static func runs(_ s: RegionalIndex.Service, on date: String, weekday: Int) -> Bool {
        if s.removed.contains(date) { return false }
        if s.added.contains(date) { return true }
        guard date >= s.start, date <= s.end else { return false }
        let i = (weekday + 5) % 7   // Calendar weekday: 1 = Sunday; days string starts on Monday
        return s.days[s.days.index(s.days.startIndex, offsetBy: i)] == "1"
    }

    /// Service dates (YYYYMMDD, weekday, "noon minus 12 h" instant) from `daysBack` days before `now` to
    /// `daysAhead` days after, in the agency's zone. Yesterday is included so trips after midnight are found.
    public static func serviceDays(around now: Date, zone: String, daysBack: Int = 1, daysAhead: Int = 1) throws -> [(date: String, weekday: Int, base: Date)] {
        guard let tz = TimeZone(identifier: zone) else { throw RegionalError.badTimeZone }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let today = cal.dateComponents([.year, .month, .day], from: now)
        var out: [(String, Int, Date)] = []
        for offset in -daysBack...daysAhead {
            var c = today
            c.hour = 12
            guard let noonToday = cal.date(from: c), let noon = cal.date(byAdding: .day, value: offset, to: noonToday) else { continue }
            let dc = cal.dateComponents([.year, .month, .day, .weekday], from: noon)
            let key = String(format: "%04d%02d%02d", dc.year!, dc.month!, dc.day!)
            out.append((key, dc.weekday!, noon.addingTimeInterval(-12 * 3600)))
        }
        return out
    }

    // MARK: building the shared model

    static func mode(_ type: Int) -> TransitMode {
        switch type {
        case 0, 900...999: return .tram
        case 1, 400...499: return .subway
        case 2, 100...199: return .rail
        case 4, 1000...1099, 1200...1299: return .ferry
        case 3, 11, 700...799: return .bus
        default: return .bus
        }
    }

    static func route(_ index: RegionalIndex, _ e: RegionalStopEvent) -> TransitRoute {
        let r = index.routes[e.routeID]
        return TransitRoute(shortName: r.flatMap { $0.shortName.isEmpty ? nil : $0.shortName },
                            longName: r.flatMap { $0.longName.isEmpty ? nil : $0.longName },
                            color: r.flatMap { $0.color.isEmpty ? nil : $0.color },
                            textColor: r.flatMap { $0.textColor.isEmpty ? nil : $0.textColor },
                            agencyName: index.short, routeID: "\(index.feedTag)_\(e.routeID)", headsign: e.headsign, tripShortName: nil)
    }

    static func stop(_ index: RegionalIndex, _ s: RegionalIndex.Stop) -> TransitStop {
        TransitStop(name: s.name, coordinate: s.coordinate, stopID: TransitStopID("\(index.feedTag)_\(s.stopID)"),
                    parentID: nil, timeZone: index.timeZone, track: nil)
    }

    static func tripID(_ index: RegionalIndex, _ e: RegionalStopEvent, date: String) -> TransitTripID? {
        let h = e.departure / 3600, m = e.departure % 3600 / 60
        guard h < 100 else { return nil }
        return TransitTripID(String(format: "%@_%02d:%02d_%@_%@", date, h, m, index.feedTag, e.tripID))
    }

    // MARK: Nearby

    /// Departures at one stop from `now - 60 s` to `now + window`, earliest first. Only boardable stops;
    /// a trip's last stop is never a departure.
    public static func departures(at stop: RegionalIndex.Stop, events: [RegionalStopEvent], index: RegionalIndex,
                                  now: Date, window: TimeInterval = 7200) throws -> [TransitDeparture] {
        let days = try serviceDays(around: now, zone: index.timeZone, daysBack: 1, daysAhead: 1)
        let ts = self.stop(index, stop)
        var out: [TransitDeparture] = []
        for d in days {
            for e in events where e.canBoard {
                guard let svc = index.services[e.serviceID], runs(svc, on: d.date, weekday: d.weekday) else { continue }
                let t = d.base.addingTimeInterval(Double(e.departure))
                guard t >= now.addingTimeInterval(-60), t <= now.addingTimeInterval(window) else { continue }
                let r = route(index, e)
                out.append(TransitDeparture(trip: tripID(index, e, date: d.date), mode: mode(index.routes[e.routeID]?.type ?? 3),
                                            route: r, stop: ts, time: TransitTime(scheduled: t)))
            }
        }
        return out.sorted { ($0.time.scheduled, $0.trip?.raw ?? "") < ($1.time.scheduled, $1.trip?.raw ?? "") }
    }

    // MARK: Direct trips (one ride, walking at each end)

    public struct Candidate: Sendable {
        public var stop: RegionalIndex.Stop
        public var events: [RegionalStopEvent]
        /// Walking between the place and this stop.
        public var walkSeconds: TimeInterval
        public var walkMeters: Double
        public init(stop: RegionalIndex.Stop, events: [RegionalStopEvent], walkSeconds: TimeInterval, walkMeters: Double) {
            self.stop = stop; self.events = events; self.walkSeconds = walkSeconds; self.walkMeters = walkMeters
        }
    }

    /// Trips that call at an origin stop and later at a destination stop (same trip, same service day,
    /// boarding allowed at one end and alighting at the other). For each trip the stop pair with the
    /// earliest arrival at the destination wins, then the least walking.
    /// Leave-at: leaving `time` or later, earliest arrival first. Arrive-by: arriving by `time`, latest first.
    public static func directTrips(from origins: [Candidate], to dests: [Candidate], from place: Coordinate, to destination: Coordinate,
                                   index: RegionalIndex, time: Date, arriveBy: Bool = false, limit: Int = 5,
                                   fetchedAt: Date) throws -> [TransitItinerary] {
        let days = try serviceDays(around: time, zone: index.timeZone, daysBack: 1, daysAhead: arriveBy ? 0 : 1)
        struct Alight { let cand: Int; let e: RegionalStopEvent }
        var alights: [String: [Alight]] = [:]
        for (ci, c) in dests.enumerated() { for e in c.events where e.canAlight { alights[e.tripID, default: []].append(Alight(cand: ci, e: e)) } }

        struct Best { var leave: Date; var arrive: Date; var walk: TimeInterval; var it: TransitItinerary }
        var best: [String: Best] = [:]
        for d in days {
            for o in origins {
                for e in o.events where e.canBoard {
                    guard let ends = alights[e.tripID], let svc = index.services[e.serviceID], runs(svc, on: d.date, weekday: d.weekday) else { continue }
                    let board = d.base.addingTimeInterval(Double(e.departure))
                    let leave = board.addingTimeInterval(-o.walkSeconds)
                    if !arriveBy && leave < time { continue }
                    for a in ends where a.e.sequence > e.sequence {
                        let dc = dests[a.cand]
                        let off = d.base.addingTimeInterval(Double(a.e.arrival))
                        let arrive = off.addingTimeInterval(dc.walkSeconds)
                        if arriveBy && arrive > time { continue }
                        let key = "\(d.date)|\(e.tripID)"
                        let walk = o.walkSeconds + dc.walkSeconds
                        if let b = best[key], (b.arrive, b.walk) <= (arrive, walk) { continue }
                        guard let trip = tripID(index, e, date: d.date) else { continue }
                        let from = stop(index, o.stop), to = stop(index, dc.stop)
                        let start = TransitStop(name: "START", coordinate: place, stopID: nil, parentID: nil, timeZone: index.timeZone, track: nil)
                        let end = TransitStop(name: "END", coordinate: destination, stopID: nil, parentID: nil, timeZone: index.timeZone, track: nil)
                        var legs: [TransitLeg] = []
                        if o.walkSeconds > 0 {
                            legs.append(TransitLeg(mode: .walk, from: start, to: from, departure: TransitTime(scheduled: leave), arrival: TransitTime(scheduled: board),
                                                   distance: o.walkMeters, trip: nil, route: TransitRoute(), intermediateStops: [], steps: [],
                                                   path: [place, o.stop.coordinate], alerts: []))
                        }
                        legs.append(TransitLeg(mode: mode(index.routes[e.routeID]?.type ?? 3), from: from, to: to,
                                               departure: TransitTime(scheduled: board), arrival: TransitTime(scheduled: off), distance: nil,
                                               trip: trip, route: route(index, e), intermediateStops: [], steps: [],
                                               path: [o.stop.coordinate, dc.stop.coordinate], alerts: []))
                        if dc.walkSeconds > 0 {
                            legs.append(TransitLeg(mode: .walk, from: to, to: end, departure: TransitTime(scheduled: off), arrival: TransitTime(scheduled: arrive),
                                                   distance: dc.walkMeters, trip: nil, route: TransitRoute(), intermediateStops: [], steps: [],
                                                   path: [dc.stop.coordinate, destination], alerts: []))
                        }
                        best[key] = Best(leave: leave, arrive: arrive, walk: walk,
                                         it: TransitItinerary(id: trip.raw, legs: legs, transfers: 0, fetchedAt: fetchedAt))
                    }
                }
            }
        }
        let sorted = arriveBy ? best.values.sorted { ($0.arrive, $0.leave) > ($1.arrive, $1.leave) }
                              : best.values.sorted { ($0.arrive, $0.walk) < ($1.arrive, $1.walk) }
        return Array(sorted.prefix(limit).map(\.it))
    }
}
