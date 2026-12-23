import CoreLocation
import Foundation
import MapKit
import NavCore
import Observation

/// Transit trip options, the trip being followed, and their live times.
/// Live times refresh every 30 s (Pace every 60 s) only while a transit screen is open: the
/// screens run `liveLoop()` in a `.task`, which SwiftUI cancels when they close.
@MainActor
@Observable
final class TransitStore {
    enum When: Equatable {
        case now
        case departAt(Date)
        case arriveBy(Date)

        var date: Date {
            switch self { case .now: return Date(); case .departAt(let d), .arriveBy(let d): return d }
        }
        var arriveBy: Bool { if case .arriveBy = self { return true }; return false }
    }

    var when: When = .now
    private(set) var itineraries: [TransitItinerary] = []
    private(set) var isLoading = false
    /// Why there are no options, or what went wrong.
    private(set) var problem: String?
    /// Problems with live data; times then show as Scheduled.
    private(set) var liveNote: String?
    var selectedID: String?
    /// Live CTA departures at a leg's boarding stop, by `boardKey(for:)`.
    private(set) var boards: [String: [BoardDeparture]] = [:]
    /// Alerts from the agencies (MBTA, CTA) for routes in the selected trip.
    private(set) var agencyAlerts: [TransitAlert] = []
    /// nil until we know; false when Metra's key isn't set up.
    private(set) var metraLive: Bool?
    private(set) var lastRefresh: Date?

    let regional = RegionalTransit()
    private var from: CLLocationCoordinate2D?
    private var to: CLLocationCoordinate2D?
    private var paceCache: (feed: RealtimeFeed, at: Date, trips: Set<String>)?
    private var lastAlerts = Date.distantPast

    var amtrakerEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "amtrakerLive") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "amtrakerLive") }
    }

    var selected: TransitItinerary? { itineraries.first { $0.id == selectedID } ?? itineraries.first }

    // MARK: planning

    func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async {
        #if DEBUG
        if frozen { return }
        #endif
        self.from = from; self.to = to
        isLoading = true
        problem = nil
        defer { isLoading = false }
        // Transitous, and the regional agencies it's missing, at the same time.
        let when = self.when
        async let local = regional.plan(from: from, to: to, time: when.date, arriveBy: when.arriveBy)
        do {
            let found: [TransitItinerary]
            do {
                found = try await TransitClient.shared.plan(from: from, to: to, time: when.date, arriveBy: when.arriveBy)
            } catch {
                // Transitous failed: regional trips can still be offered.
                let r = await local
                if r.isEmpty { throw error }
                found = []
            }
            let extra = await local
            // Trips that only walk are left to Walk mode.
            itineraries = (found + extra).filter { !$0.transitLegs.isEmpty }
            if !extra.isEmpty {
                itineraries.sort { when.arriveBy ? $0.arrival.scheduled > $1.arrival.scheduled : $0.arrival.scheduled < $1.arrival.scheduled }
            }
            if !itineraries.contains(where: { $0.id == selectedID }) { selectedID = itineraries.first?.id }
            if itineraries.isEmpty {
                problem = "No transit found for this trip at that time. Apple Maps may know more."
            } else {
                await refresh()
            }
        } catch {
            itineraries = []
            problem = (error as? LocalizedError)?.errorDescription ?? "Couldn't plan this trip."
        }
    }

    func replan() async {
        guard let from, let to else { return }
        await plan(from: from, to: to)
    }

    func clear() {
        #if DEBUG
        if frozen { return }
        #endif
        itineraries = []; problem = nil; liveNote = nil; selectedID = nil; boards = [:]; agencyAlerts = []
        from = nil; to = nil; when = .now
    }

    var bestDuration: TimeInterval? {
        itineraries.map { $0.arrival.scheduled.timeIntervalSince($0.departure.scheduled) }.min()
    }

    #if DEBUG
    /// Screenshot job: fixed options, no network refreshes.
    private(set) var frozen = false
    func showDemo(_ its: [TransitItinerary]) {
        frozen = true
        itineraries = its
        selectedID = its.first?.id
        problem = nil
        isLoading = false
    }
    #endif

    // MARK: live times

    /// Runs while a transit screen is open.
    func liveLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled { break }
            await refresh()
        }
    }

    /// Adds live times to every option (or just the followed trip). Never blocks the screen.
    func refresh(only: String? = nil) async {
        #if DEBUG
        if frozen { return }
        #endif
        let now = Date()
        var its = itineraries.filter { only == nil || $0.id == only }
        guard !its.isEmpty else { return }
        let client = TransitClient.shared
        var notes: [String] = []

        // 1. Transitous stop times, one request per stop (shared across options).
        struct StopQuery: Hashable { let stop: String; let arriveBy: Bool; let time: Date }
        var queries = Set<StopQuery>()
        for it in its { for leg in it.legs where leg.isTransit && leg.arrival.scheduled > now.addingTimeInterval(-300)
                && leg.trip?.feedTag.hasPrefix("rg-") != true {
            let boarding = leg.departure.scheduled > now.addingTimeInterval(-60)
            guard let stop = (boarding ? leg.from : leg.to).stopID?.raw else { continue }
            let at = boarding ? leg.departure.scheduled : leg.arrival.scheduled
            // Round to 5 minutes so options at the same stop share one request.
            let start = max(now.addingTimeInterval(-120), at.addingTimeInterval(-300))
            queries.insert(StopQuery(stop: stop, arriveBy: !boarding, time: Date(timeIntervalSince1970: (start.timeIntervalSince1970 / 300).rounded(.down) * 300)))
        } }
        let boardsFound: [TransitDeparture] = await withTaskGroup(of: [TransitDeparture].self) { g in
            for q in queries { g.addTask { (try? await client.stopTimes(stop: q.stop, time: q.time, arriveBy: q.arriveBy, count: 20)) ?? [] } }
            var all: [TransitDeparture] = []
            for await r in g { all += r }
            return all
        }
        for i in its.indices { LiveOverlay.apply(stopTimes: boardsFound, to: &its[i]) }

        let legs = its.flatMap(\.legs).filter { $0.isTransit && $0.arrival.scheduled > now.addingTimeInterval(-300) }

        // 2. MBTA through our Worker: track numbers, and live times Transitous lacks.
        let mbtaTrips = Set(legs.filter { $0.trip?.feed == .mbta && ($0.mode == .rail || !$0.departure.isLive(at: now)) }.compactMap(\.trip?.agencyTripID))
        for id in mbtaTrips {
            do {
                let (r, got) = try await client.mbtaTrip(id)
                for i in its.indices { LiveOverlay.apply(mbta: r, receivedAt: got, to: &its[i]) }
            } catch { notes.append(note(error, "MBTA")) }
        }

        // 3. Pace, directly, at most once a minute.
        let paceTrips = Set(legs.filter { $0.trip?.feed == .pace }.compactMap(\.trip?.agencyTripID))
        if !paceTrips.isEmpty {
            if let c = paceCache, now.timeIntervalSince(c.at) < 60, paceTrips.isSubset(of: c.trips) {
                for i in its.indices { LiveOverlay.apply(feed: c.feed, source: .pace, receivedAt: c.at, to: &its[i]) }
            } else {
                do {
                    let (f, got) = try await client.paceFeed(onlyTrips: paceTrips)
                    paceCache = (f, got, paceTrips)
                    for i in its.indices { LiveOverlay.apply(feed: f, source: .pace, receivedAt: got, to: &its[i]) }
                } catch { notes.append(note(error, "Pace")) }
            }
        }

        // 4. Metra through our Worker (Scheduled until its key is set up).
        let metraTrips = Set(legs.filter { $0.trip?.feed == .metra }.compactMap(\.trip?.agencyTripID))
        if !metraTrips.isEmpty, metraLive != false {
            do {
                let (f, got) = try await client.metraFeed(onlyTrips: metraTrips)
                metraLive = true
                for i in its.indices { LiveOverlay.apply(feed: f, source: .metra, receivedAt: got, to: &its[i]) }
            } catch TransitClient.Failure.notConfigured {
                metraLive = false
            } catch { notes.append(note(error, "Metra")) }
        }

        // 5. Amtraker (unofficial), only for trains Transitous has no live time for.
        if amtrakerEnabled {
            let trains = Set(legs.filter { $0.trip?.feed == .amtrak && !$0.departure.isLive(at: now) }.compactMap(\.route.tripShortName))
            for n in trains {
                if let r = try? await client.amtraker(train: n) {
                    for i in its.indices { LiveOverlay.apply(amtraker: r.0, receivedAt: r.1, to: &its[i]) }
                }
            }
        }

        // 6. CTA: live departures at the boarding stop (no trip ids to match).
        var newBoards = boards
        for leg in legs where leg.trip?.feed == .cta && leg.departure.scheduled > now.addingTimeInterval(-60)
            && leg.departure.scheduled < now.addingTimeInterval(5400) {
            guard let stop = leg.from.stopID?.agencyStopID else { continue }
            let route = StopBoard.ctaRoute(for: leg)
            do {
                let r: (WorkerReport, Date)
                if leg.mode == .bus { r = try await client.ctaBus(stop: stop, route: route) } else { r = try await client.ctaTrain(stop: stop) }
                let got = r.1
                newBoards[boardKey(for: leg)] = StopBoard.departures(r.0, receivedAt: got, route: route, now: now)
            } catch { notes.append(note(error, "CTA")) }
        }
        boards = newBoards

        // 7. Regional agencies' own feeds (only those that passed their check).
        notes += await regional.applyLive(to: &its, now: now)

        // 8. Agency alerts for the shown trip, once a minute.
        if now.timeIntervalSince(lastAlerts) > 60, let shown = (only.flatMap { id in its.first { $0.id == id } }) ?? its.first {
            lastAlerts = now
            var alerts: [TransitAlert] = []
            let mbtaRoutes = shown.transitLegs.filter { $0.trip?.feed == .mbta }.compactMap { $0.route.routeID.flatMap(TransitStopID.init)?.agencyStopID }
            if !mbtaRoutes.isEmpty, let r = try? await client.mbtaAlerts(routes: Array(Set(mbtaRoutes))) {
                alerts += (r.alerts ?? []).map(TransitAlert.init(mbta:))
            }
            let ctaRoutes = shown.transitLegs.filter { $0.trip?.feed == .cta }.compactMap(StopBoard.ctaRoute(for:))
            if !ctaRoutes.isEmpty, let a = try? await client.ctaAlerts(routes: Array(Set(ctaRoutes))) { alerts += a }
            agencyAlerts = alerts
        }

        // Keep the user's order and anything not refreshed.
        for it in its { if let k = itineraries.firstIndex(where: { $0.id == it.id }) { itineraries[k] = it } }
        lastRefresh = now
        liveNote = notes.isEmpty ? nil : Array(Set(notes)).sorted().joined(separator: " ")
    }

    func boardKey(for leg: TransitLeg) -> String {
        "\(leg.from.stopID?.raw ?? "")|\(leg.route.routeID ?? leg.route.shortName ?? "")"
    }

    private func note(_ error: Error, _ agency: String) -> String {
        if (error as? TransitClient.Failure) == .offline { return "No internet: times shown are the schedule." }
        return "\(agency) live times unavailable right now; showing the schedule."
    }

    // MARK: recents (the last transit destinations)

    private let recentsKey = "transitRecents.v1"

    var recents: [Favorite] {
        guard let d = UserDefaults.standard.data(forKey: recentsKey), let r = try? JSONDecoder().decode([Favorite].self, from: d) else { return [] }
        return r
    }

    func remember(_ item: MKMapItem) {
        let c = item.placemark.coordinate
        var r = recents.filter { abs($0.latitude - c.latitude) > 0.0003 || abs($0.longitude - c.longitude) > 0.0003 }
        r.insert(Favorite(name: item.name ?? "Place", latitude: c.latitude, longitude: c.longitude, address: item.placemark.title), at: 0)
        if let d = try? JSONEncoder().encode(Array(r.prefix(8))) { UserDefaults.standard.set(d, forKey: recentsKey) }
    }
}
