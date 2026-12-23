import Foundation

/// Reads Transitous (MOTIS) /api/v5/plan and /api/v5/stoptimes answers into NavCore types.
public enum TransitousDecoder {
    public enum DecodeError: Error, Equatable { case badJSON(String), badTime(String) }

    /// Itineraries from a plan answer. Trips nobody can board (MBTA non-revenue moves) are removed.
    public static func itineraries(_ data: Data, fetchedAt: Date) throws -> [TransitItinerary] {
        let plan: MPlan
        do { plan = try JSONDecoder().decode(MPlan.self, from: data) } catch { throw DecodeError.badJSON(String(describing: error)) }
        var out: [TransitItinerary] = []
        for (i, it) in (plan.itineraries ?? []).enumerated() {
            let legs = try it.legs.map { try leg($0, fetchedAt: fetchedAt) }
            if legs.contains(where: { $0.trip?.isNonRevenue == true }) { continue }
            let id = legs.compactMap(\.trip?.raw).joined(separator: "+")
            out.append(TransitItinerary(id: id.isEmpty ? "walk-\(i)" : id, legs: legs, transfers: it.transfers ?? max(0, legs.filter(\.isTransit).count - 1), fetchedAt: fetchedAt))
        }
        return out
    }

    /// Departures at a stop (or arrivals with arriveBy), for nearby boards and live refresh.
    public static func stopTimes(_ data: Data, fetchedAt: Date) throws -> [TransitDeparture] {
        let st: MStopTimes
        do { st = try JSONDecoder().decode(MStopTimes.self, from: data) } catch { throw DecodeError.badJSON(String(describing: error)) }
        return try st.stopTimes.compactMap { s in
            let trip = TransitTripID(s.tripId)
            if trip?.isNonRevenue == true { return nil }
            let stop = try place(s.place)
            let dep = try time(scheduled: s.place.scheduledDeparture ?? s.place.scheduledArrival, actual: s.place.departure ?? s.place.arrival,
                               realTime: s.realTime, reason: s.place.departureTimestampReason ?? s.place.arrivalTimestampReason,
                               cancelled: (s.tripCancelled ?? false) || (s.cancelled ?? false), fetchedAt: fetchedAt)
            guard let dep else { return nil }
            let route = TransitRoute(shortName: s.routeShortName, longName: s.routeLongName, color: s.routeColor, textColor: s.routeTextColor,
                                     agencyName: s.agencyName, routeID: s.routeId, headsign: s.headsign, tripShortName: s.tripShortName)
            return TransitDeparture(trip: trip, mode: TransitMode(motis: s.mode), route: route, stop: stop, time: dep)
        }
    }

    // MARK: conversion

    static func leg(_ l: MLeg, fetchedAt: Date) throws -> TransitLeg {
        let cancelled = l.cancelled ?? false
        let from = try place(l.from), to = try place(l.to)
        guard let dep = try time(scheduled: l.scheduledStartTime, actual: l.startTime, realTime: l.realTime,
                                 reason: l.from.departureTimestampReason, cancelled: cancelled || (l.from.cancelled ?? false), fetchedAt: fetchedAt),
              let arr = try time(scheduled: l.scheduledEndTime, actual: l.endTime, realTime: l.realTime,
                                 reason: l.to.arrivalTimestampReason, cancelled: cancelled || (l.to.cancelled ?? false), fetchedAt: fetchedAt)
        else { throw DecodeError.badTime("leg without times") }
        let stops = try (l.intermediateStops ?? []).map { p -> TransitStopEvent in
            TransitStopEvent(stop: try place(p),
                             arrival: try time(scheduled: p.scheduledArrival, actual: p.arrival, realTime: l.realTime, reason: p.arrivalTimestampReason, cancelled: p.cancelled ?? false, fetchedAt: fetchedAt),
                             departure: try time(scheduled: p.scheduledDeparture, actual: p.departure, realTime: l.realTime, reason: p.departureTimestampReason, cancelled: p.cancelled ?? false, fetchedAt: fetchedAt))
        }
        var alerts: [TransitAlert] = []
        var seen = Set<String>()
        for (n, a) in ((l.alerts ?? []) + (l.from.alerts ?? []) + (l.to.alerts ?? [])).enumerated() where seen.insert(a.headerText).inserted {
            alerts.append(TransitAlert(id: "\(l.tripId ?? "leg")-\(n)", header: a.headerText, details: a.descriptionText.flatMap { $0.isEmpty ? nil : $0 },
                                       severity: a.severityLevel == "SEVERE" ? .severe : a.severityLevel == "WARNING" ? .warning : .info, url: a.url))
        }
        let path = l.legGeometry.map { PolylineCodec.decode($0.points, precision: pow(10, Double($0.precision ?? 5))) } ?? []
        return TransitLeg(
            mode: TransitMode(motis: l.mode), from: from, to: to, departure: dep, arrival: arr, distance: l.distance,
            trip: l.tripId.flatMap(TransitTripID.init),
            route: TransitRoute(shortName: l.routeShortName, longName: l.routeLongName, color: l.routeColor, textColor: l.routeTextColor,
                                agencyName: l.agencyName, routeID: l.routeId, headsign: l.headsign, tripShortName: l.tripShortName),
            intermediateStops: stops,
            steps: (l.steps ?? []).map { WalkStep(direction: $0.relativeDirection ?? "CONTINUE", street: $0.streetName ?? "", meters: $0.distance ?? 0) },
            path: path, alerts: alerts)
    }

    static func place(_ p: MPlace) throws -> TransitStop {
        TransitStop(name: p.name, coordinate: Coordinate(lat: p.lat, lon: p.lon), stopID: p.stopId.flatMap(TransitStopID.init),
                    parentID: p.parentId.flatMap(TransitStopID.init), timeZone: p.tz, track: p.track ?? p.scheduledTrack)
    }

    /// Live only when MOTIS says this stop's time came from real-time data.
    static func time(scheduled: String?, actual: String?, realTime: Bool, reason: String?, cancelled: Bool, fetchedAt: Date) throws -> TransitTime? {
        guard let scheduled else { return nil }
        let s = try parseDate(scheduled)
        var t = TransitTime(scheduled: s, cancelled: cancelled)
        let fromRealtime = realTime && reason != nil && reason != "NO_RT_DATA" && reason != "INCONSISTENT_RT" && reason != "SCHEDULED"
        if fromRealtime, let actual { t.setLive(try parseDate(actual), source: .transitous, updatedAt: fetchedAt) }
        return t
    }

    /// "2026-12-23T14:02:00Z", with optional fractional seconds or an offset.
    public static func parseDate(_ s: String) throws -> Date {
        guard let d = ISODate.parse(s) else { throw DecodeError.badTime(s) }
        return d
    }

    // MARK: wire types (only the fields used)

    struct MPlan: Decodable { let itineraries: [MItinerary]? }
    struct MItinerary: Decodable { let legs: [MLeg]; let transfers: Int? }
    struct MGeometry: Decodable { let points: String; let precision: Int? }
    struct MStep: Decodable { let relativeDirection: String?; let streetName: String?; let distance: Double? }
    struct MAlert: Decodable { let headerText: String; let descriptionText: String?; let severityLevel: String?; let url: String? }
    struct MPlace: Decodable {
        let name: String; let lat: Double; let lon: Double
        let stopId: String?; let parentId: String?; let tz: String?
        let arrival: String?; let departure: String?; let scheduledArrival: String?; let scheduledDeparture: String?
        let track: String?; let scheduledTrack: String?; let cancelled: Bool?
        let arrivalTimestampReason: String?; let departureTimestampReason: String?
        let alerts: [MAlert]?
    }
    struct MLeg: Decodable {
        let mode: String; let from: MPlace; let to: MPlace
        let startTime: String?; let endTime: String?; let scheduledStartTime: String?; let scheduledEndTime: String?
        let realTime: Bool; let distance: Double?
        let tripId: String?; let routeId: String?; let routeShortName: String?; let routeLongName: String?
        let routeColor: String?; let routeTextColor: String?; let agencyName: String?; let headsign: String?; let tripShortName: String?
        let cancelled: Bool?; let intermediateStops: [MPlace]?; let legGeometry: MGeometry?; let steps: [MStep]?; let alerts: [MAlert]?
    }
    struct MStopTimes: Decodable { let stopTimes: [MStopTime] }
    struct MStopTime: Decodable {
        let place: MPlace; let mode: String; let realTime: Bool; let tripId: String
        let headsign: String?; let routeId: String?; let routeShortName: String?; let routeLongName: String?
        let routeColor: String?; let routeTextColor: String?; let agencyName: String?; let tripShortName: String?
        let cancelled: Bool?; let tripCancelled: Bool?
    }
}

/// One departure on a stop board.
public struct TransitDeparture: Sendable, Equatable {
    public var trip: TransitTripID?
    public var mode: TransitMode
    public var route: TransitRoute
    public var stop: TransitStop
    public var time: TransitTime
}

/// Small, allocation-free ISO-8601 reader ("2026-12-23T14:02:00Z", "…:00.123Z", "…-05:00").
enum ISODate {
    static func parse(_ s: String) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 19, b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 32, b[13] == 58, b[16] == 58 else { return nil }
        func num(_ i: Int, _ n: Int) -> Int? {
            var v = 0
            for k in i..<(i + n) { let c = Int(b[k]) - 48; guard c >= 0, c <= 9 else { return nil }; v = v * 10 + c }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2), let h = num(11, 2), let mi = num(14, 2), let sec = num(17, 2),
              (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, sec < 61 else { return nil }
        var i = 19
        var frac = 0.0
        if i < b.count, b[i] == 46 {
            i += 1; var scale = 0.1
            while i < b.count, b[i] >= 48, b[i] <= 57 { frac += Double(b[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var offset = 0
        if i < b.count {
            if b[i] == 90 || b[i] == 122 { i += 1 }
            else if b[i] == 43 || b[i] == 45, b.count >= i + 6, let oh = num(i + 1, 2), let om = num(i + (b[i + 3] == 58 ? 4 : 3), 2) {
                offset = (oh * 3600 + om * 60) * (b[i] == 45 ? -1 : 1)
                i += b[i + 3] == 58 ? 6 : 5
            } else { return nil }
        } else { return nil } // no zone: refuse to guess
        guard i == b.count else { return nil }
        let days = daysFromCivil(y, mo, d)
        return Date(timeIntervalSince1970: Double(days * 86400 + h * 3600 + mi * 60 + sec - offset) + frac)
    }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm).
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}
