import CoreLocation
import Foundation
import MapKit
import NavCore
import Observation

/// Gas (1.0.13): the fuel estimate, station searches through the Worker (Google prices), and the in-app pings.
///
/// - Prices live only in memory, for the current trip; nothing about stations or prices is written to disk.
/// - Searches go through the Worker, which holds the Google key and counts every search (30 a day, 900 a month).
///   At the limit, with no internet, or with no key, Apple's own station list is shown without prices.
/// - Most trips use no search; the advisor allows at most 3.
@MainActor
@Observable
final class GasStore {
    enum Grade: String, CaseIterable, Identifiable, Codable {
        case regular, midgrade, premium, diesel
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum Source: Equatable {
        case google(found: Int)
        /// Apple's station list, without prices; `why` says why Google wasn't asked.
        case apple(why: String)
    }

    var fuel: FuelLevel { didSet { save() } }
    var grade: Grade { didSet { UserDefaults.standard.set(grade.rawValue, forKey: "gasGrade"); regrade(); if grade != oldValue { onGradeChange?() } } }
    /// The grade as NavCore knows it (for the area price).
    var fuelGrade: FuelGrade { FuelGrade(rawValue: grade.rawValue) ?? .regular }
    /// A new grade reprices every route (the area price is per grade).
    @ObservationIgnored var onGradeChange: (() -> Void)?
    var includeMembers: Bool { didSet { UserDefaults.standard.set(includeMembers, forKey: "gasMembers") } }

    /// The current trip's stations (memory only).
    private(set) var stations: [GasStation] = []
    /// The last answer as received (memory only), so a new grade re-reads it without a new search.
    @ObservationIgnored private var raw: (stations: [GasClient.Station], here: CLLocationCoordinate2D, line: Polyline?)?
    private(set) var source: Source?
    private(set) var searching = false
    private(set) var searchedAt: Date?
    /// What to show while driving or before leaving; cleared by "Not now" or after 30 s on screen.
    private(set) var ping: GasPing?
    private(set) var pingVisible = false
    @ObservationIgnored private var pingShownFor: TimeInterval = 0
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private(set) var advisor = GasAdvisor()
    @ObservationIgnored private var lastFix: CLLocation?
    @ObservationIgnored private var startedTrip = false
    @ObservationIgnored private var buttonSearches = 0

    init() {
        fuel = Self.load() ?? FuelLevel()
        grade = UserDefaults.standard.string(forKey: "gasGrade").flatMap(Grade.init(rawValue:)) ?? .regular
        includeMembers = UserDefaults.standard.bool(forKey: "gasMembers")
    }

    // MARK: fuel estimate (saved on the phone)

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("fuel.json")
    }
    private static func load() -> FuelLevel? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(FuelLevel.self, from: $0) } }
    private func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(fuel).write(to: Self.file, options: .atomic)
    }

    func fraction(_ v: VehicleCost) -> Double? { v.kind == .gas ? fuel.fraction(mpg: v.rangeMPG) : nil }
    func range(_ v: VehicleCost) -> Double? { v.kind == .gas ? fuel.rangeMiles(mpg: v.rangeMPG) : nil }

    /// "About ½ tank, about 180 mi" (always "about").
    func levelText(_ v: VehicleCost) -> String? {
        guard let f = fraction(v), let r = range(v) else { return nil }
        let eighths = Int((f * 8).rounded())
        let words = ["empty", "⅛ tank", "¼ tank", "⅜ tank", "½ tank", "⅝ tank", "¾ tank", "⅞ tank", "full"][max(0, min(8, eighths))]
        return "About \(words), about \(Int(r.rounded())) mi"
    }

    // MARK: trips

    /// A new trip (a destination was chosen): a fresh advisor, and the last trip's prices are dropped.
    func newTrip() {
        advisor = GasAdvisor()
        stations = []; source = nil; searchedAt = nil; raw = nil
        ping = nil; pingVisible = false; pingShownFor = 0
        lastFix = nil; startedTrip = false; buttonSearches = 0
    }

    /// Driving: subtract the miles, and maybe search and ping. Directions and stories always come first.
    func tick(location: CLLocation, session: NavigationSession, vehicle: VehicleCost) {
        defer { lastFix = location }
        if let last = lastFix, location.horizontalAccuracy >= 0, location.horizontalAccuracy < 50 {
            let miles = location.distance(from: last) / Geo.metersPerMile
            if miles > 0.005 { fuel.drove(miles: miles) }
        }
        let now = Date()
        let dt = now.timeIntervalSince(lastTick); lastTick = now
        let atStart = !startedTrip; startedTrip = true
        let f = fraction(vehicle), r = range(vehicle)
        let remaining = session.state.remainingDistance / Geo.metersPerMile
        if !searching, advisor.shouldSearch(fraction: f, range: r, remainingMiles: remaining,
                                             longestGapAhead: longestGapAhead(session), atStart: atStart) == .search {
            Task { await searchAlong(session.route.polyline, from: location.coordinate, vehicle: vehicle) }
        }
        // Show a waiting ping only in a quiet moment; hide it again before a direction or under a story.
        let quiet = advisor.canShow(window: session.guidanceWindow, speaking: session.isSpeaking,
                                    storyPlaying: session.stories?.nowPlaying != nil)
        if ping != nil {
            pingVisible = quiet
            if quiet { pingShownFor += dt }
            if pingShownFor > 30 { ping = nil; pingVisible = false }
        }
    }

    /// The longest stretch ahead on the route with no station found (only known after a route search).
    private func longestGapAhead(_ session: NavigationSession) -> Double? {
        guard case .google = source, !stations.isEmpty else { return nil }
        let line = session.route.polyline
        let here = session.state.distanceAlong
        var marks = stations.compactMap { line.project($0.coordinate).map(\.distanceAlong) }.filter { $0 > here }.sorted()
        guard !marks.isEmpty else { return nil }
        marks.insert(here, at: 0); marks.append(line.length)
        return zip(marks, marks.dropFirst()).map { $1 - $0 }.max().map { $0 / Geo.metersPerMile }
    }

    private func regrade() {
        guard let raw else { return }
        stations = raw.stations.compactMap { station($0, here: raw.here, line: raw.line) }
    }

    #if DEBUG
    /// Sample stations for screenshots (Demo.swift). No search is made.
    func demo(stations: [GasStation], ping: GasPing?) {
        self.stations = stations
        source = .google(found: stations.count)
        searchedAt = Date()
        self.ping = ping
        pingVisible = ping != nil
    }
    #endif

    func notNow() { advisor.notNow(); ping = nil; pingVisible = false }

    // MARK: searches

    /// Before leaving (over half a tank): one check only if the trip would end with under 40 miles left.
    func checkBeforeLeaving(route: MKRoute, from here: CLLocationCoordinate2D, vehicle: VehicleCost) async {
        let f = fraction(vehicle), r = range(vehicle)
        // Only over half a tank: previewing routes must not spend searches; the other bands check once driving.
        guard GasAdvisor.band(fraction: f, range: r) == .high,
              advisor.shouldSearch(fraction: f, range: r, remainingMiles: route.distance / Geo.metersPerMile, atStart: true) == .search else { return }
        startedTrip = true
        await searchAlong(NavRoute(route).polyline, from: here, vehicle: vehicle, atStart: true)
    }

    /// The Gas button: stations along the route when driving, otherwise around here. Counts toward the trip's 3.
    func searchFromButton(route: Polyline?, here: CLLocationCoordinate2D, vehicle: VehicleCost) async {
        // Reuse this trip's results for 10 minutes, and never go past 3 searches a trip in all.
        if let t = searchedAt, Date().timeIntervalSince(t) < 600, !stations.isEmpty { return }
        guard advisor.searchesThisTrip + buttonSearches < advisor.config.maxSearchesPerTrip else { return }
        buttonSearches += 1
        if let route { await searchAlong(route, from: here, vehicle: vehicle, fromButton: true) }
        else { await searchNearby(here, vehicle: vehicle) }
    }

    private func searchAlong(_ line: Polyline, from here: CLLocationCoordinate2D, vehicle: VehicleCost, fromButton: Bool = false, atStart: Bool = false) async {
        // What's left of the route, thinned to at most 400 points.
        let start = line.project(Coordinate(here))?.distanceAlong ?? 0
        let pts = line.points
        var ahead = [Coordinate(here)]
        var along = 0.0
        for i in 1..<max(1, pts.count) {
            along += Geo.distance(pts[i - 1], pts[i])
            if along > start { ahead.append(pts[i]) }
        }
        let step = max(1, ahead.count / 400)
        let thin = ahead.enumerated().filter { $0.offset % step == 0 || $0.offset == ahead.count - 1 }.map(\.element)
        let body: [String: Any] = ["mode": "route", "polyline": PolylineCodec.encode(thin),
                                   "origin": ["lat": here.latitude, "lon": here.longitude]]
        await run(body, here: here, line: line, vehicle: vehicle, fromButton: fromButton, atStart: atStart)
    }

    private func searchNearby(_ here: CLLocationCoordinate2D, vehicle: VehicleCost) async {
        await run(["mode": "nearby", "lat": here.latitude, "lon": here.longitude, "radiusM": 8000], here: here, line: nil, vehicle: vehicle, fromButton: true)
    }

    private func run(_ body: [String: Any], here: CLLocationCoordinate2D, line: Polyline?, vehicle: VehicleCost, fromButton: Bool, atStart: Bool = false) async {
        searching = true
        defer { searching = false }
        let result = await GasClient.search(body)
        searchedAt = Date()
        switch result {
        case .stations(let list):
            raw = (list, here, line)
            stations = list.compactMap { station($0, here: here, line: line) }
            source = .google(found: stations.count)
        case .unavailable(let why):
            stations = await appleStations(near: here, line: line)
            source = .apple(why: why)
        }
        guard !fromButton else { return }
        let f = fraction(vehicle), r = range(vehicle)
        let tank = fuel.tankGallons ?? 12
        let toFill = max(0, tank - (fuel.gallons(mpg: vehicle.rangeMPG) ?? tank / 2))
        if let p = advisor.ping(stations: stations, fraction: f, range: r, gallonsToFill: toFill, mpg: vehicle.rangeMPG ?? 25,
                                now: Date(), includeMembers: includeMembers, atStart: atStart) {
            ping = p; pingShownFor = 0
        }
    }

    /// Detour estimate: out to the station and back to the route on local roads (1.4 × the straight distance, 25 mph,
    /// plus a minute to pull in). Shown as "about".
    private func station(_ s: GasClient.Station, here: CLLocationCoordinate2D, line: Polyline?) -> GasStation? {
        let c = Coordinate(lat: s.lat, lon: s.lon)
        let off = line?.project(c)?.distanceFromLine ?? Geo.distance(Coordinate(here), c)
        let oneWayMiles = off * 1.4 / Geo.metersPerMile
        let miles = (line == nil ? 1 : 2) * oneWayMiles
        let p = s.prices[grade.rawValue]
        return GasStation(id: s.id, name: s.name, coordinate: c, price: p?.price, priceUpdated: p?.updated.map { Date(timeIntervalSince1970: $0) },
                          detourMinutes: miles / 25 * 60 + 1, detourMiles: miles, isOpen: s.openNow ?? true,
                          membersOnly: Self.membersOnly(s.name))
    }

    static func membersOnly(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["costco", "sam's club", "sams club", "bj's", "bjs wholesale"].contains { n.contains($0) }
    }

    /// Apple's gas stations near here (no prices), for when Google isn't asked.
    private func appleStations(near here: CLLocationCoordinate2D, line: Polyline?) async -> [GasStation] {
        let req = MKLocalPointsOfInterestRequest(center: here, radius: 8000)
        req.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
        guard let items = try? await MKLocalSearch(request: req).start().mapItems else { return [] }
        return items.prefix(20).compactMap { item in
            let c = item.placemark.coordinate
            return station(GasClient.Station(id: "apple-\(c.latitude),\(c.longitude)", name: item.name ?? "Gas station", lat: c.latitude, lon: c.longitude,
                                             openNow: nil, prices: [:]), here: here, line: line)
        }
    }

    // MARK: adding the stop

    /// Finds the station again through Apple Maps, for routing.
    static func mapItem(for s: GasStation) async -> MKMapItem {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = s.name
        req.region = MKCoordinateRegion(center: s.coordinate.cl, latitudinalMeters: 600, longitudinalMeters: 600)
        req.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
        if let items = try? await MKLocalSearch(request: req).start().mapItems,
           let best = items.min(by: { Geo.distance(Coordinate($0.placemark.coordinate), s.coordinate) < Geo.distance(Coordinate($1.placemark.coordinate), s.coordinate) }),
           Geo.distance(Coordinate(best.placemark.coordinate), s.coordinate) < 250 {
            return best
        }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: s.coordinate.cl))
        item.name = s.name
        return item
    }
}

/// The Worker's /gas/v1/search. The app token comes from the build (a GitHub secret); without it, no search is made.
enum GasClient {
    struct Station: Decodable {
        struct Price: Decodable { var price: Double; var updated: Double? }
        var id: String
        var name: String
        var lat: Double
        var lon: Double
        var openNow: Bool?
        var prices: [String: Price]
    }
    enum Result { case stations([Station]), unavailable(String) }

    static func search(_ body: [String: Any]) async -> Result {
        guard let base = BuildConfig.etaServerURL, let token = BuildConfig.gasAppToken else { return .unavailable("Gas prices aren't set up in this build.") }
        var req = URLRequest(url: base.appendingPathComponent("gas/v1/search"))
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(token, forHTTPHeaderField: "x-freeman-app")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        struct Answer: Decodable { var stations: [Station]?; var limited: Bool? }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let a = try? JSONDecoder().decode(Answer.self, from: data)
            if a?.limited == true { return .unavailable("Today's price searches are used up.") }
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let s = a?.stations else { return .unavailable("Prices aren't available right now.") }
            return .stations(s)
        } catch {
            return .unavailable("No internet connection.")
        }
    }
}
