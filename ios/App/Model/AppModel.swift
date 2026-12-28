import MapKit
import NavCore
import UIKit
import Observation
import SwiftUI

/// App-wide state: search, route preview, the active navigation, settings.
@MainActor
@Observable
final class AppModel {
    /// One model for the screens and for Siri and Shortcuts, which can start Just Ride with no screen at all.
    static let shared = AppModel()

    enum Phase: Equatable { case browsing, preview, navigating, transit, riding }

    let location = LocationService()
    let search = SearchService()
    let favorites = FavoritesStore()
    let roads = RoadLibrary()
    let share = ShareETAService()
    let voicePack = VoicePackStore()
    let transit = TransitStore()
    let stories = StoryStore()
    let tolls = TollStore()
    let gas = GasStore()
    let gasPrices = GasPriceStore()
    var showGas = false
    /// After a gas stop: the trip's real destination, offered on the arrival card.
    var continueTo: MKMapItem?
    /// Cost of each route on the card (drive only), parallel to `routes`.
    private(set) var routeCosts: [RouteCost?] = []
    /// The car form opened from the route card, on the field that's missing.
    var carField: CarField?
    /// Out and back, each priced on its own route; nil until asked for.
    private(set) var roundTrip: RouteCost?
    private(set) var loadingRoundTrip = false
    /// The cost estimated when the trip started (shown on arrival and saved to the history).
    private(set) var tripCost: RouteCost?
    /// The toll list sheet (tapping a route's cost).
    var tollListCost: RouteCost?
    /// Trip Journal sheet (after a trip with stories).
    var showJournal = false
    /// Just Ride, while it's running. It goes on while a destination is being picked.
    private(set) var ride: JustRide?
    /// Stories on the current train ride of a transit trip.
    var trainStories: StoryTrip?
    private var trainClock: Task<Void, Never>?
    private var trainLegIndex: Int?
    /// The transit option being followed (phase .transit).
    var transitTrip: String?
    var showNearby = false

    var phase: Phase = .browsing
    var destination: MKMapItem?
    /// The routes on the card and map for the current mode and toll choice.
    var routes: [MKRoute] = []
    /// Drive, Walk, Transit or Ride. Changing it re-picks the routes.
    var travelMode: TravelMode = .drive { didSet { if travelMode != oldValue { showRoutes() } } }
    /// This trip's Avoid Tolls switch; starts from the setting.
    var avoidTolls = false { didSet { if avoidTolls != oldValue { showRoutes() } } }
    var avoidTollsByDefault: Bool {
        get { UserDefaults.standard.bool(forKey: "avoidTolls") }
        set { UserDefaults.standard.set(newValue, forKey: "avoidTolls") }
    }
    private(set) var tollAdvice: TollAdvice = .unknown
    /// nil = that request failed.
    private var fastestRoutes: [MKRoute]?
    private var avoidingRoutes: [MKRoute]?
    private var walkingRoutes: [MKRoute]?
    var selectedRouteIndex = 0
    var lookAroundScene: MKLookAroundScene?
    var session: NavigationSession?
    var errorMessage: String?
    var isLoadingRoutes = false
    /// The car on the map: the latest fix (or the demo's).
    var carLocation: CLLocation?
    /// Search sheet height.
    var searchDetent: PresentationDetent = .height(SearchPanel.collapsedHeight)
    var showSettings = false
    /// Screens pushed inside Settings (the demo opens the recorder this way).
    var settingsPath: [SettingsPage] = []

    /// Pre-filled text to present after a trip link is created.
    var pendingShare: (recipients: [String], body: String)?

    var speedChimeEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "speedChime") }
        set { UserDefaults.standard.set(newValue, forKey: "speedChime"); session?.speedChimeEnabled = newValue }
    }

    var selectedRoute: MKRoute? { routes.indices.contains(selectedRouteIndex) ? routes[selectedRouteIndex] : nil }

    private var isSetUp = false

    /// Callbacks between the parts. Runs once, from the first screen or from a Shortcut.
    func setUp() {
        guard !isSetUp else { return }
        isSetUp = true
        stories.narrator = voicePack
        stories.onSettings = { [weak self] in self?.storySettingsChanged() }
        stories.onStories = { [weak self] list in
            self?.ride?.add(list); self?.session?.stories?.add(list); self?.trainStories?.add(list)
        }
        location.onLocation = { [weak self] l in
            Task { @MainActor in
                LocationServiceProxy.lastCoordinate = l.coordinate
                #if DEBUG
                if Demo.isRunning { return }
                #endif
                self?.carLocation = l
                self?.session?.handle(location: l)
                if let self, let s = self.session, !s.walking, !s.hasArrived {
                    self.gas.tick(location: l, session: s, vehicle: self.tolls.vehicle)
                }
                self?.ride?.moved(to: l)
                self?.transitLocation(l)
            }
        }
        location.requestPermission()
    }

    func onLaunch() async {
        setUp()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        DebugLog.shared.write("launch: CorpseGPS \(version)")
        // A changed car, price or payment reprices every route on the card right away.
        tolls.onChange = { [weak self] in self?.refreshCosts() }
        // The automatic gas price: where the route starts, the chosen grade, typed price or fill-ups.
        tolls.priceQuote = { [weak self] start in
            guard let self else { return nil }
            return self.gasPrices.quote(at: start, grade: self.gas.fuelGrade, vehicle: self.tolls.vehicle)
        }
        gasPrices.onChange = { [weak self] in self?.refreshCosts() }
        gas.onGradeChange = { [weak self] in self?.refreshCosts() }
        #if DEBUG
        if let scenario = Demo.requested {
            roads.load()
            await Demo.run(scenario, model: self)
            await Demo.markReady(scenario)
            return
        }
        #endif
        roads.load()
        Task {
            for _ in 0..<20 where location.lastLocation == nil { try? await Task.sleep(for: .seconds(1)) }
            stories.atLaunch(near: location.lastLocation.map { Coordinate($0.coordinate) })
        }
        Task { await tolls.refreshIfDue() }
        Task { await gasPrices.refreshIfDue() }
        if roads.base == nil { await roads.downloadBase() }
    }

    // MARK: search -> preview

    func choose(_ item: MKMapItem, keepGas: Bool = false) async {
        if !keepGas { gas.newTrip(); continueTo = nil }
        destination = item
        phase = .preview
        routes = []
        fastestRoutes = nil; avoidingRoutes = nil; walkingRoutes = nil
        tollAdvice = .unknown
        roundTrip = nil
        transit.clear()
        avoidTolls = avoidTollsByDefault
        lookAroundScene = nil
        await loadRoutes()
        if !keepGas, travelMode == .drive, let r = selectedRoute, let here = (carLocation ?? location.lastLocation)?.coordinate {
            let vehicle = tolls.vehicle
            Task { await gas.checkBeforeLeaving(route: r, from: here, vehicle: vehicle) }
        }
        lookAroundScene = try? await MKLookAroundSceneRequest(mapItem: item).scene
    }

    func loadRoutes() async {
        guard let destination else { return }
        guard let here = (carLocation ?? location.lastLocation)?.coordinate else {
            errorMessage = "Waiting for your location."
            return
        }
        isLoadingRoutes = true
        defer { isLoadingRoutes = false }
        // Fastest, toll-free, walking and transit, all at once.
        let to = destination.placemark.coordinate
        async let planned: Void = transit.plan(from: here, to: to)
        async let any = Self.attempt { try await RouteService.routes(from: here, to: destination) }
        async let avoid = Self.attempt { try await RouteService.routes(from: here, to: destination, avoidTolls: true) }
        async let walk = Self.attempt { try await RouteService.routes(from: here, to: destination, type: .walking) }
        let (f, a, w, _) = await (any, avoid, walk, planned)
        fastestRoutes = f.routes; avoidingRoutes = a.routes; walkingRoutes = w.routes
        tollAdvice = TollAdvice.compare(fastest: f.routes?.map(\.summary), avoiding: a.routes?.map(\.summary))
        showRoutes()
        // Stories: fetch the story areas this trip passes through now, so they're on the phone before it starts.
        if stories.isOn, let r = f.routes?.first { Task { await stories.prepare(for: NavRoute(r).polyline) } }
        if routes.isEmpty, travelMode != .transit, travelMode != .ride || f.routes == nil {
            let failure = (travelMode == .walk ? w.error : f.error)
            errorMessage = failure.map { "Couldn't get directions: \($0.localizedDescription)" }
                ?? (travelMode == .walk ? "No walking route found." : "No driving route found.")
        }
    }

    private static func attempt(_ work: () async throws -> [MKRoute]) async -> (routes: [MKRoute]?, error: Error?) {
        do { return (try await work(), nil) } catch { return (nil, error) }
    }

    /// Picks what the card shows from the routes already fetched. No network.
    func showRoutes() {
        switch travelMode {
        case .walk:
            routes = walkingRoutes ?? []
        case .transit:
            routes = []   // the transit options draw themselves
        case .drive, .ride:
            let f = fastestRoutes ?? [], a = avoidingRoutes ?? []
            if avoidTolls && avoidingRoutes == nil {
                routes = f   // the toll-free request failed; the rows still say which routes have tolls
            } else {
                routes = TollAdvice.routesToShow(avoidTolls: avoidTolls, fastest: f.map(\.summary), avoiding: a.map(\.summary))
                    .map { $0.fromAvoiding ? a[$0.index] : f[$0.index] }
            }
        }
        selectedRouteIndex = 0
        refreshCosts()
    }

    /// Prices every driving route on the card (tolls + gas). Walking, transit and rides show no toll prices.
    func refreshCosts() {
        guard travelMode == .drive else { routeCosts = []; return }
        let now = Date()
        let costs: [RouteCost?] = routes.map { tolls.cost(for: $0, departure: now) }
        let changed = costs != routeCosts
        routeCosts = costs
        roundTrip = nil
        if changed { for (i, c) in costs.enumerated() { if let c { tolls.logCost(c, route: routes[i], index: i) } } }
    }

    /// Prices the way back on its own route (some tolls charge one direction only), then adds it to the way out.
    func loadRoundTrip() async {
        guard let destination, let out = selectedRoute, let outCost = routeCosts.indices.contains(selectedRouteIndex) ? routeCosts[selectedRouteIndex] : nil,
              let here = (carLocation ?? location.lastLocation)?.coordinate else { return }
        loadingRoundTrip = true
        defer { loadingRoundTrip = false }
        let home = MKMapItem(placemark: MKPlacemark(coordinate: here))
        let start = MKMapItem(placemark: MKPlacemark(coordinate: destination.placemark.coordinate))
        guard let back = try? await RouteService.routes(from: start.placemark.coordinate, to: home, avoidTolls: avoidTolls).first else {
            errorMessage = "Couldn't get the way back for a round-trip price."
            return
        }
        let backCost = tolls.cost(for: back, departure: Date().addingTimeInterval(out.expectedTravelTime))
        roundTrip = RouteCost(trip: TripCost.roundTrip(outCost.trip, backCost.trip), highTolls: nil,
                              seconds: out.expectedTravelTime + back.expectedTravelTime)
    }

    /// Quickest time for a mode, for the mode picker. nil while loading or if there is no route.
    func bestTime(for mode: TravelMode) -> TimeInterval? {
        let list: [MKRoute]?
        switch mode {
        case .walk: list = walkingRoutes
        case .drive, .ride: list = avoidTolls ? routes(forDrive: true) : fastestRoutes
        case .transit: return transit.bestDuration
        }
        return list?.map(\.expectedTravelTime).min()
    }

    private func routes(forDrive: Bool) -> [MKRoute]? {
        guard let f = fastestRoutes else { return nil }
        let a = avoidingRoutes ?? []
        return TollAdvice.routesToShow(avoidTolls: true, fastest: f.map(\.summary), avoiding: a.map(\.summary))
            .map { $0.fromAvoiding ? a[$0.index] : f[$0.index] }
    }

    func cancelPreview() {
        phase = ride == nil ? .browsing : .riding
        destination = nil
        routes = []
        lookAroundScene = nil
        transitTrip = nil
        transit.clear()
    }

    // MARK: navigation

    func startNavigation() {
        if travelMode == .transit { startTransitTrip(); return }
        guard travelMode == .drive || travelMode == .walk, let route = selectedRoute, let destination else { return }
        let walking = travelMode == .walk
        let s = NavigationSession(route: route, destination: destination, narrator: voicePack.narrator,
                                  roads: walking ? nil : roads.source, share: share,
                                  walking: walking, avoidTolls: !walking && avoidTolls)
        s.speedChimeEnabled = speedChimeEnabled
        s.isGasStop = continueTo != nil
        tripCost = walking ? nil : (routeCosts.indices.contains(selectedRouteIndex) ? routeCosts[selectedRouteIndex] : nil)
        if !walking {
            let store = tolls
            s.tollEstimate = { route in store.tolls(for: route)?.estimate }
            s.startingTolls = tripCost?.trip.tolls
        }
        // Just Ride hands over: same history, no opening line, no story told twice.
        let carry = ride?.end()
        ride = nil
        session = s
        phase = .navigating
        location.beginNavigation(walking: walking)
        UIApplication.shared.isIdleTimerDisabled = true
        s.start()
        if !walking && stories.isOn {
            startStories(on: s, midTrip: carry != nil, carry: carry)
        }
        if let fav = favorites.matching(destination), let to = fav.autoShareRecipient, !to.isEmpty {
            Task { await shareETA(recipients: [to]) }
        }
    }

    /// The stories on the phone work at once; newer files and Wikipedia squares join as they arrive.
    private func startStories(on s: NavigationSession, midTrip: Bool, carry: StoryCarry? = nil) {
        s.stories = StoryTrip(store: stories, pack: voicePack, train: false, midTrip: midTrip, carry: carry)
        Task { await stories.prepare(for: s.route.polyline) }
    }

    /// Stories turned on, off, or changed. The trip that's running follows right away.
    private func storySettingsChanged() {
        ride?.applySettings()
        trainStories?.applySettings()
        if let s = session, !s.walking, !s.hasArrived {
            if let t = s.stories { t.applySettings() } else if stories.isOn { startStories(on: s, midTrip: true) }
        }
        if ride == nil && session == nil && trainStories == nil { stories.noTrip() }
    }

    // MARK: Just Ride

    func startJustRide() {
        setUp()
        guard session == nil, phase != .transit else { return }
        if ride == nil {
            if !stories.isOn { stories.level = .more }
            if stories.shouldAsk { stories.answered(on: true) }
            location.beginRide()
            let r = JustRide(store: stories, pack: voicePack, at: location.lastLocation)
            r.onStop = { [weak self] in self?.endJustRide() }
            ride = r
            DebugLog.shared.write("just ride: started")
        }
        cancelPreview()
        phase = .riding
    }

    func endJustRide() {
        guard let r = ride else { return }
        ride = nil
        r.end()
        location.endNavigation()
        if phase == .riding { phase = .browsing }
        DebugLog.shared.write("just ride: ended. \(stories.reason)")
    }

    /// "Tell me one now", while parked. Returns a reason when there's nothing to tell.
    func tellOneNow(_ teller: ParkedStoryTeller, avoiding last: String?) async -> String? {
        guard isParked else { return "This works while you're parked." }
        guard let here = (carLocation ?? location.lastLocation)?.coordinate else { return "Waiting for your location." }
        let c = Coordinate(here)
        await stories.wiki.load(around: c)
        guard let s = RideDirector.nearest(stories.stories(mode: "ride"), to: c, memory: stories.memory, avoiding: last) else {
            return stories.wiki.state == .offline ? StoryQuiet.noSignal.plainWords : "There's nothing within 25 miles to tell yet."
        }
        stories.told(s)
        teller.tell(s, store: stories, pack: voicePack)
        return nil
    }

    /// Not on a trip and not moving: "Filled up" is offered only then.
    var isParked: Bool {
        guard session == nil, phase != .transit else { return false }
        return (location.lastLocation?.speed ?? 0) < 2
    }

    /// The trip's cost as it stands: tolls recounted after any reroute, gas for the miles already driven
    /// plus the current route (the same as the start estimate until a reroute).
    func liveCost(_ s: NavigationSession) -> RouteCost? {
        guard !s.walking, let start = tripCost else { return nil }
        var c = start
        if let t = s.tolls { c.trip.tolls = t }
        c.highTolls = nil
        // The price chosen for where the trip started; the car's MPG as it is now.
        let car = tolls.vehicle.kind == .gas && start.car?.kind == .gas
            ? { var v = tolls.vehicle; v.pricePerGallon = start.car?.pricePerGallon; return v }() : tolls.vehicle
        c.trip.energy = s.odometer.energy(vehicle: car, routeMeters: s.route.length, routeSeconds: s.route.expectedTravelTime)
        c.trip.energyWord = car.energyWord
        c.missing = car.missing
        c.car = car
        return c
    }

    /// At the end: arrived (or ended by hand within 400 m) is the whole trip; ended earlier is marked unfinished
    /// and its gas is for the miles actually driven.
    func finalCost(_ s: NavigationSession) -> (cost: RouteCost, unfinished: Bool)? {
        guard var c = liveCost(s) else { return nil }
        if TripOdometer.finished(arrived: s.hasArrived, remainingMeters: s.state.remainingDistance) { return (c, false) }
        c.trip.energy = s.odometer.drivenEnergy(vehicle: c.car ?? tolls.vehicle, plusAlong: s.state.distanceAlong,
                                                seconds: s.state.distanceAlong / max(1, s.route.length) * s.route.expectedTravelTime)
        return (c, true)
    }

    func endNavigation() {
        if let s = session, let f = finalCost(s) {
            tolls.record(destination: s.destinationName, cost: f.cost, unfinished: f.unfinished)
        }
        tripCost = nil
        let hadStories = session?.stories != nil
        session?.stop(lastLocation: location.lastLocation)
        if hadStories, !stories.journal.isEmpty, stories.journal.first.map({ Date().timeIntervalSince($0.date) < 60 }) == true {
            // After the search sheet is back up.
            Task { try? await Task.sleep(for: .milliseconds(700)); showJournal = true }
        }
        session = nil
        location.endNavigation()
        UIApplication.shared.isIdleTimerDisabled = false
        cancelPreview()
    }

    func shareETA(recipients: [String] = []) async {
        guard let s = session else { return }
        do {
            let url = try await share.start(destinationName: s.destination.name)
            let body = "Heading to \(s.destinationName), ETA \(Format.clock(s.arrivalDate)). Live: \(url.absoluteString)"
            if MessageComposeView.canSend {
                pendingShare = (recipients, body)
            } else {
                UIPasteboard.general.string = body
                errorMessage = "Texting isn't available, so the link was copied."
            }
        } catch {
            errorMessage = "Couldn't start sharing: \(error.localizedDescription)"
        }
    }
}

// MARK: transit trips

extension AppModel {
    func startTransitTrip() {
        guard let it = transit.selected, let destination else { return }
        ride?.end()
        ride = nil
        transitTrip = it.id
        transit.remember(destination)
        phase = .transit
        // Location keeps coming while the trip is followed, for the shared ETA and arrival.
        location.beginNavigation(walking: true)
        // Underground there are no fixes, so train stories run on a clock.
        trainClock?.cancel()
        trainClock = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.phase == .transit, let it = self.followedItinerary { self.followTrain(it) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        if let fav = favorites.matching(destination), let to = fav.autoShareRecipient, !to.isEmpty {
            Task { await shareTransitETA(recipients: [to]) }
        }
    }

    var followedItinerary: TransitItinerary? { transitTrip.flatMap { id in transit.itineraries.first { $0.id == id } } }

    func endTransitTrip(arrived: Bool = false) {
        trainClock?.cancel(); trainClock = nil
        endTrainStories()
        share.end(arrived ? .arrived : .ended, lastLocation: location.lastLocation)
        location.endNavigation()
        cancelPreview()
    }

    func shareTransitETA(recipients: [String] = []) async {
        guard let it = followedItinerary, let d = destination else { return }
        do {
            let url = try await share.start(destinationName: d.name)
            let arrive = TransitClock.format(it.expectedArrival(at: Date()).shown(at: Date()), zone: it.legs.last?.to.timeZone, deviceZone: .current)
            let body = "Heading to \(d.name ?? "my destination") by transit, arriving about \(arrive). Live: \(url.absoluteString)"
            if let l = location.lastLocation { transitLocation(l, force: true) }
            if MessageComposeView.canSend {
                pendingShare = (recipients, body)
            } else {
                UIPasteboard.general.string = body
                errorMessage = "Texting isn't available, so the link was copied."
            }
        } catch {
            errorMessage = "Couldn't start sharing: \(error.localizedDescription)"
        }
    }

    /// While a transit trip is followed: keep the shared ETA current and notice arrival.
    func transitLocation(_ l: CLLocation, force: Bool = false) {
        guard phase == .transit, let it = followedItinerary, let d = destination else { return }
        let target = CLLocation(latitude: d.placemark.coordinate.latitude, longitude: d.placemark.coordinate.longitude)
        let left = l.distance(from: target)
        if left < TripEnd.arrivalRadius, it.legs.last.map({ $0.mode == .walk || $0.arrival.scheduled < Date().addingTimeInterval(600) }) ?? true {
            endTransitTrip(arrived: true)
            return
        }
        share.update(lat: l.coordinate.latitude, lon: l.coordinate.longitude, heading: l.course >= 0 ? l.course : nil,
                     speedMph: l.speed >= 0 ? l.speed / Geo.metersPerMile * 3600 : nil,
                     eta: it.expectedArrival(at: Date()).shown(at: Date()), remainingMiles: left / Geo.metersPerMile, destinationName: d.name)
    }

    /// On a train, subway or trolley leg, stories follow the train's line, with no direction rules.
    private func followTrain(_ it: TransitItinerary) {
        guard stories.onTrains, stories.isOn || trainStories != nil else { endTrainStories(); return }
        let now = Date()
        let leg = it.legs.indices.first { i in
            let g = it.legs[i]
            return [.rail, .subway, .tram].contains(g.mode) && g.path.count > 1 && !g.cancelled
                && g.departure.shown(at: now) <= now && g.arrival.shown(at: now) > now
        }
        guard let i = leg else { endTrainStories(); return }
        if trainLegIndex != i {
            endTrainStories()
            trainLegIndex = i
            let path = Polyline(it.legs[i].path)
            let t = StoryTrip(store: stories, pack: voicePack, train: true)
            t.setRoute(path, destination: nil)
            trainStories = t
            Task { await stories.prepare(for: path) }
        }
        trainStories?.tickTrain(leg: it.legs[i], location: location.lastLocation)
    }

    func endTrainStories() {
        trainStories?.end()
        trainStories = nil
        trainLegIndex = nil
    }
}

// MARK: gas

extension AppModel {
    /// The Gas button: along the route when driving or previewing a drive, otherwise around here.
    func searchGas() async {
        guard let here = (carLocation ?? location.lastLocation)?.coordinate else { return }
        let line: Polyline? = session.map { $0.route.polyline } ?? (phase == .preview && travelMode == .drive ? selectedRoute.map { NavRoute($0).polyline } : nil)
        await gas.searchFromButton(route: line, here: here, vehicle: tolls.vehicle)
    }

    /// One tap: drive to the station now, then offer the real destination on arrival.
    func addGasStop(_ s: GasStation) async {
        let final = continueTo ?? session?.destination ?? destination
        let item = await GasStore.mapItem(for: s)
        let wasDriving = session != nil
        if wasDriving {
            session?.stop(lastLocation: location.lastLocation, endShare: false)
            session = nil
            location.endNavigation()
        }
        gas.notNow()
        travelMode = .drive
        await choose(item, keepGas: true)
        continueTo = final
        if wasDriving, selectedRoute != nil { startNavigation() }
    }

    /// From the arrival card at a gas stop.
    func continueAfterStop() async {
        guard let next = continueTo else { return }
        continueTo = nil
        if let s = session, let f = finalCost(s) { tolls.record(destination: s.destinationName, cost: f.cost, unfinished: f.unfinished) }
        session?.stop(lastLocation: location.lastLocation, endShare: false)
        session = nil
        location.endNavigation()
        travelMode = .drive
        await choose(next, keepGas: true)
        if selectedRoute != nil { startNavigation() }
    }
}

extension MKRoute {
    var summary: RouteSummary { RouteSummary(seconds: expectedTravelTime, hasTolls: hasTolls) }
}
