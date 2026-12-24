import CoreLocation
import MapKit
import NavCore
import Observation

/// One active navigation: owns the GuidanceEngine, turns location fixes into speech, lane and
/// speed-limit UI, reroutes, ETA refreshes and shared-ETA updates.
@MainActor
@Observable
final class NavigationSession {
    let destination: MKMapItem
    private(set) var mkRoute: MKRoute
    private(set) var engine: GuidanceEngine
    private(set) var lanes: [Int: LaneGuidance] = [:]
    private(set) var speedLimit: SpeedLimitResult?
    private(set) var isRerouting = false
    private(set) var hasArrived = false
    private(set) var currentSpeedMph: Double = 0
    /// On foot: walking guidance, no lanes, no speed limits, no speed.
    let walking: Bool
    /// The trip's Avoid Tolls choice; reroutes keep it.
    let avoidTolls: Bool
    /// The driver asked to avoid tolls but the current route has them (no toll-free way found).
    private(set) var tollWarning = false
    /// Trip cost: the tolls estimated at the start; a reroute recounts what's left and keeps what was passed.
    var startingTolls: TollEstimate? { didSet { tolls = startingTolls } }
    private(set) var tolls: TollEstimate?
    /// Set only when a reroute changed the toll estimate; the trip bar shows it until the next change.
    private(set) var tollChange: String?
    @ObservationIgnored var tollEstimate: ((MKRoute) -> TollEstimate?)?
    /// Miles and minutes driven on earlier routes of this trip (gas after a reroute counts them).
    private(set) var odometer = TripOdometer()
    @ObservationIgnored private var routeStartClock = 0.0
    /// Lane matching belongs to one route: a reroute or End makes older results stale.
    @ObservationIgnored private var laneJobs = RouteJobs()
    @ObservationIgnored private var laneTask: Task<Void, Never>?

    @ObservationIgnored private let narrator: Narrator
    @ObservationIgnored private let roads: RoadSource?
    @ObservationIgnored private let share: ShareETAService
    @ObservationIgnored private var matchedSegmentIds: Set<Int64> = []
    @ObservationIgnored private var lastSpeedLookup = Date.distantPast
    @ObservationIgnored private var lastETARefresh = Date()
    @ObservationIgnored private var lastChime = Date.distantPast
    @ObservationIgnored private var clockStart = Date()
    @ObservationIgnored var speedChimeEnabled = false
    @ObservationIgnored private var speakingUntil = Date.distantPast
    /// This leg goes to a gas stop on the way somewhere else.
    @ObservationIgnored var isGasStop = false
    /// Stories (Beta) for this drive, when they're on. Reads guidance; guidance never waits for it.
    var stories: StoryTrip? {
        didSet { stories?.setRoute(route.polyline, destination: Coordinate(destination.placemark.coordinate)) }
    }

    init(route: MKRoute, destination: MKMapItem, narrator: Narrator, roads: RoadSource?, share: ShareETAService,
         walking: Bool = false, avoidTolls: Bool = false) {
        self.walking = walking
        self.avoidTolls = avoidTolls
        self.tollWarning = avoidTolls && route.hasTolls
        self.mkRoute = route
        self.destination = destination
        self.narrator = narrator
        self.roads = walking ? nil : roads
        self.share = share
        self.engine = GuidanceEngine(route: NavRoute(route), config: walking ? .walking : GuidanceConfig(),
                                     estimator: narrator.durationEstimator)
        logRoute(engine.route)
        computeLanes()
    }

    #if DEBUG
    /// Sample data for screenshots (Demo.swift). Never in release builds.
    func demo(lanes: LaneGuidance?, limit: SpeedLimitResult?, mph: Double, arrived: Bool = false) {
        if let lanes { self.lanes[state.upcomingStep] = lanes }
        speedLimit = limit
        currentSpeedMph = mph
        hasArrived = arrived
    }
    #endif

    // MARK: derived state for the UI

    var state: GuidanceState { engine.state }
    var route: NavRoute { engine.route }
    var upcomingStep: RouteStep? { route.steps.indices.contains(state.upcomingStep) ? route.steps[state.upcomingStep] : nil }
    var upcomingLanes: LaneGuidance? { lanes[state.upcomingStep] }
    var arrivalDate: Date { Date().addingTimeInterval(state.remainingTime) }
    var destinationName: String { destination.name ?? "your destination" }
    /// The same quiet-time window Stories uses (gas pings wait for it too).
    var guidanceWindow: StoryGuidanceWindow { engine.storyWindow() }
    /// A direction is being spoken (estimated from its length).
    var isSpeaking: Bool { Date() < speakingUntil }

    // MARK: lifecycle

    func start() {
        clockStart = Date()
        handle(engine.start(at: 0))
    }

    /// `endShare: false` when the trip goes on to a gas stop or on from one: a shared ETA keeps running.
    func stop(lastLocation: CLLocation?, endShare: Bool = true) {
        laneJobs.cancel()
        laneTask?.cancel()
        stories?.end()
        stories = nil
        narrator.stop()
        guard endShare else { return }
        let destinations = [Coordinate(destination.placemark.coordinate)] + [route.polyline.points.last].compactMap { $0 }
        share.end(TripEnd.outcome(guidanceArrived: hasArrived, last: lastLocation.map { Coordinate($0.coordinate) },
                                  destinations: destinations),
                  lastLocation: lastLocation)
    }

    private var clock: Double { Date().timeIntervalSince(clockStart) }

    func handle(location: CLLocation) {
        guard !hasArrived else { return }
        let fix = LocationFix(location, clock: clock)
        currentSpeedMph = max(0, location.speed) * 2.236936
        handle(engine.update(fix))
        stories?.tick(engine: engine, location: location)
        updateSpeedLimit(fix)
        refreshETAIfNeeded(from: location.coordinate)
        share.update(lat: location.coordinate.latitude, lon: location.coordinate.longitude,
                     heading: location.course >= 0 ? location.course : nil,
                     speedMph: location.speed >= 0 ? currentSpeedMph : nil,
                     eta: arrivalDate, remainingMiles: state.remainingDistance / Geo.metersPerMile,
                     destinationName: destination.name)
    }

    private func handle(_ events: [GuidanceEvent]) {
        for e in events {
            switch e {
            case .announce(let a):
                // Directions always win: any story stops before the direction starts.
                stories?.directionStarting(seconds: narrator.durationEstimator.duration(of: a.utterance), along: state.distanceAlong)
                speakingUntil = Date().addingTimeInterval(narrator.durationEstimator.duration(of: a.utterance))
                narrator.speak(a.utterance)
                DebugLog.shared.write("say[\(a.kind.rawValue) step \(a.stepIndex)]: \(a.text)")
            case .stepAdvanced(let i):
                DebugLog.shared.write("step -> \(i)")
            case .offRoute:
                DebugLog.shared.write("off route at \(String(format: "%.0f", state.distanceAlong)) m, \(String(format: "%.0f", state.distanceFromRoute)) m from line")
                Task { await reroute() }
            case .arrived:
                hasArrived = true
                stories?.arrived()
                if !isGasStop { share.end(.arrived) }   // a gas stop isn't the end of a shared trip
                DebugLog.shared.write("arrived")
            }
        }
    }

    // MARK: rerouting and ETA

    private func reroute() async {
        guard !isRerouting, let here = LocationServiceProxy.lastCoordinate else { return }
        isRerouting = true
        defer { isRerouting = false }
        do {
            guard let r = try await RouteService.routes(from: here, to: destination, type: transportType,
                                                         avoidTolls: avoidTolls, alternates: false).first else { return }
            let passedAlong = state.distanceAlong
            odometer.reroute(passedAlong: passedAlong, elapsed: clock - routeStartClock)
            routeStartClock = clock
            mkRoute = r
            tollWarning = avoidTolls && r.hasTolls
            recountTolls(newRoute: r, passedAlong: passedAlong)
            engine.replaceRoute(NavRoute(r), at: clock)
            stories?.setRoute(engine.route.polyline, destination: Coordinate(destination.placemark.coordinate))
            logRoute(engine.route)
            computeLanes()
        } catch {
            DebugLog.shared.write("reroute failed: \(error.localizedDescription)")
        }
    }

    /// Keeps the tolls already passed on the old route, prices the new one, and notes a change on screen (no speech).
    private func recountTolls(newRoute r: MKRoute, passedAlong: Double) {
        guard let old = tolls, let ahead = tollEstimate?(r) else { return }
        let passed = old.split(at: passedAlong).passed
        let updated = TollEstimate.combine([passed, ahead])
        if updated.label != old.label {
            tollChange = "Tolls now \(updated.label.prefix(1).lowercased() + updated.label.dropFirst())"
            DebugLog.shared.write("tolls after reroute: \(old.label) -> \(updated.label)")
        }
        tolls = updated
    }

    private var transportType: MKDirectionsTransportType { walking ? .walking : .automobile }

    private func refreshETAIfNeeded(from c: CLLocationCoordinate2D) {
        guard Date().timeIntervalSince(lastETARefresh) > 120 else { return }
        lastETARefresh = Date()
        Task {
            if let t = try? await RouteService.eta(from: c, to: destination, type: transportType) { engine.updateRemainingTime(t) }
        }
    }

    // MARK: roads: lanes and speed limits

    /// Matches the route to the road file: the first 20 miles first (lanes for the next turns appear quickly),
    /// then the rest in the background. Results for a route that has since been replaced or ended are dropped.
    private func computeLanes() {
        laneTask?.cancel()
        lanes = [:]; matchedSegmentIds = []
        guard let roads else { return }
        let r = engine.route
        let job = laneJobs.begin()
        let firstStretch = 20 * Geo.metersPerMile
        let started = Date()
        laneTask = Task.detached(priority: .utility) { [weak self] in
            let matcher = MapMatcher()
            let long = r.polyline.length > firstStretch * 1.25
            var matches = long ? matcher.match(r.polyline, roads: roads, range: 0...firstStretch) : matcher.match(r.polyline, roads: roads)
            if Task.isCancelled { return }
            let first = NavigationSession.laneResult(r, matches)
            guard await self?.acceptLanes(first, matches: matches, job: job, label: long ? "first 20 mi" : "route", started: started) == true,
                  long, !Task.isCancelled else { return }
            matches = MapMatcher.merge(matches, matcher.match(r.polyline, roads: roads, range: firstStretch...r.polyline.length))
            if Task.isCancelled { return }
            _ = await self?.acceptLanes(NavigationSession.laneResult(r, matches), matches: matches, job: job, label: "rest of route", started: started)
        }
    }

    nonisolated private static func laneResult(_ r: NavRoute, _ matches: [MatchedSample?]) -> [Int: LaneGuidance] {
        var result: [Int: LaneGuidance] = [:]
        for i in r.steps.indices.dropFirst() {
            let s = r.steps[i]
            let next = r.steps.indices.contains(i + 1) ? r.steps[i + 1] : nil
            if let g = LaneAdvisor.guidance(matches: matches, maneuverDistance: s.maneuverDistance, kind: s.maneuver.kind,
                                            nextKind: next?.maneuver.kind, nextDistance: next?.maneuverDistance) {
                result[i] = g
            }
        }
        return result
    }

    /// Takes lane results only if they belong to the route now being driven.
    private func acceptLanes(_ result: [Int: LaneGuidance], matches: [MatchedSample?], job: Int, label: String, started: Date) -> Bool {
        guard laneJobs.isCurrent(job), !hasArrived else {
            DebugLog.shared.write("road match (\(label)) dropped: the route changed")
            return false
        }
        lanes = result
        matchedSegmentIds = Set(matches.compactMap { $0?.segment.id })
        let done = matches.compactMap { $0 }.count
        let tried = matches.isEmpty ? 1 : matches.count
        DebugLog.shared.write("road match (\(label)): \(Int(Double(done) / Double(tried) * 100))% of route samples, lane guidance at \(result.count) maneuvers, \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        return true
    }

    private func updateSpeedLimit(_ fix: LocationFix) {
        guard let roads, Date().timeIntervalSince(lastSpeedLookup) >= 1 else { return }
        lastSpeedLookup = Date()
        let preferred = matchedSegmentIds
        Task.detached(priority: .userInitiated) {
            let r = SpeedLimitResolver().limit(at: fix, roads: roads, preferred: preferred)
            await MainActor.run {
                self.speedLimit = r
                if self.speedChimeEnabled, let r, r.source == .posted,
                   self.currentSpeedMph > Double(r.mph) + 5,
                   Date().timeIntervalSince(self.lastChime) > 30 {
                    self.lastChime = Date()
                    NavAudioSession.chime()
                }
            }
        }
    }

    private func logRoute(_ r: NavRoute) {
        DebugLog.shared.write("route: \(Int(r.length)) m, \(r.steps.count) steps")
        for (i, s) in r.steps.enumerated() {
            var flags = ""
            if s.usedAngleFallback { flags += " [ANGLE-FALLBACK]" }
            if s.sideDisagreement { flags += " [SIDE-DISAGREEMENT]" }
            DebugLog.shared.write("  step \(i) @\(Int(s.maneuverDistance))m angle=\(s.turnAngle.map { String(format: "%.0f", $0) } ?? "-") raw=\"\(s.instructionText)\" -> \(s.maneuver.kind.rawValue)\(flags)")
        }
    }
}

/// Last known coordinate, shared so reroutes start from where the car actually is.
@MainActor
enum LocationServiceProxy {
    static var lastCoordinate: CLLocationCoordinate2D?
}
