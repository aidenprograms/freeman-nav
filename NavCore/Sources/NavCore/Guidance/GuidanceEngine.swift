import Foundation

public struct LocationFix: Sendable, Equatable {
    public var coordinate: Coordinate
    /// Degrees clockwise from north, nil when invalid (CLLocation.course < 0).
    public var course: Double?
    /// Meters per second, nil when invalid.
    public var speed: Double?
    /// Meters (CLLocation.horizontalAccuracy).
    public var horizontalAccuracy: Double
    /// Seconds on any monotonic clock.
    public var timestamp: Double

    public init(coordinate: Coordinate, course: Double? = nil, speed: Double? = nil, horizontalAccuracy: Double = 5, timestamp: Double) {
        self.coordinate = coordinate; self.course = course; self.speed = speed
        self.horizontalAccuracy = horizontalAccuracy; self.timestamp = timestamp
    }
}

public struct GuidanceConfig: Sendable {
    public var stepPassedMargin = 15.0
    public var offRouteDistance = 50.0
    public var offRouteConsecutiveFixes = 3
    public var offRouteHeadingDiff = 60.0
    public var offRouteSustainedSeconds = 10.0
    public var rerouteMinInterval = 15.0
    /// Fixes worse than this never count toward off-route (tunnels, urban canyons).
    public var maxAccuracyForOffRoute = 65.0
    /// Off-route is not checked until the car has been on the route once, or this many seconds pass.
    public var joinGraceSeconds = 45.0
    public var arrivalRadius = 25.0
    public var townLeadTime = 6.0
    public var highwayLeadTime = 12.0
    /// Above this speed (m/s, ~49 mph) the highway announcement tiers apply.
    public var highwaySpeed = 22.0
    public var chainDistance = 300.0
    /// A town heads-up is given only if the turn is more than this many seconds away (0: whenever it fits
    /// before the final prompt; walking uses 15). Driving was 30, which skipped it at 31 mph and up.
    public var cityEarlyMinSeconds = 0.0
    /// The short "Turn left." just before the turn, this many seconds ahead (nil: off, as on foot).
    public var turnNowLead: ClosedRange<Double>? = 2.5...5.0
    /// Seconds of quiet the turn-now prompt needs after the last prompt ends.
    public var turnNowGap = 1.0
    /// After a start or a reroute, turn prompts wait until this many fixes in a row point along the route
    /// (or the car has moved `settleDistance` along it). Off-route checks never wait. 0: off.
    public var settleFixes = 2
    public var settleDistance = 40.0
    public var settleHeadingDiff = 45.0
    /// Arrival without reaching the route's last meters: slow (under `dwellSpeed`) for `dwellSeconds`
    /// in a parking lot or off the road near the destination, or for `dwellOnRoadSeconds` close to it on the road.
    public var dwellSpeed = 2.0
    public var dwellSeconds = 8.0
    public var dwellRadius = 150.0
    public var dwellOffRoad = 10.0
    public var dwellOnRoadSeconds = 120.0
    public var dwellOnRoadRadius = 60.0
    /// Heads-up distances below highway speed, and at highway speed.
    public var cityEarlyTiers: [DistanceTier] = [.quarterMile]
    public var highwayEarlyTiers: [DistanceTier] = [.twoMiles, .oneMile, .quarterMile]
    /// If set, a fix that moves progress further ahead than this (plus the distance the speed
    /// allows) is held back until `jumpConfirmFixes` fixes in a row agree. Off for driving.
    public var maxForwardJump: Double? = nil
    public var jumpConfirmFixes = 3
    public init() {}

    /// On foot: one "In 300 feet" heads-up, then the turn itself about 15-20 m before the corner.
    /// Walkers are slow and their GPS heading is noisy, so off-route needs a wider heading
    /// difference and leans on time spent away from the route. Uses only the recorded phrases.
    public static var walking: GuidanceConfig {
        var c = GuidanceConfig()
        c.stepPassedMargin = 10
        c.offRouteDistance = 35
        c.offRouteHeadingDiff = 90
        c.offRouteSustainedSeconds = 15
        c.rerouteMinInterval = 20
        c.joinGraceSeconds = 60
        c.arrivalRadius = 20
        c.townLeadTime = 8
        c.highwayLeadTime = 8
        c.highwaySpeed = .infinity          // never the highway tiers on foot
        c.chainDistance = 40
        c.cityEarlyTiers = [.ft300]
        c.cityEarlyMinSeconds = 15            // 300 ft is only ~22 s away at a run
        c.highwayEarlyTiers = []
        c.turnNowLead = nil
        c.settleFixes = 0
        c.dwellSeconds = .infinity; c.dwellOnRoadSeconds = .infinity
        // Near a corner, one noisy fix can sit closer to the next street than to this one.
        c.maxForwardJump = 20
        return c
    }
}

public enum AnnouncementKind: String, Sendable, Equatable {
    case early, final, system
    /// The short prompt just before the turn ("Turn left."), 3-5 s ahead.
    case now
}

public struct Announcement: Sendable, Equatable {
    public var stepIndex: Int
    public var kind: AnnouncementKind
    public var tier: DistanceTier?
    public var utterance: Utterance
    public var text: String { utterance.text }
}

public enum GuidanceEvent: Sendable, Equatable {
    case announce(Announcement)
    case stepAdvanced(Int)
    /// The app should request a new route from the current location.
    case offRoute
    case arrived
}

public struct GuidanceState: Sendable, Equatable {
    public var distanceAlong = 0.0
    /// Index into route.steps of the next maneuver.
    public var upcomingStep = 1
    public var distanceToManeuver = 0.0
    public var remainingDistance = 0.0
    public var remainingTime = 0.0
    public var snapped: Coordinate?
    public var distanceFromRoute = 0.0
    public var isOffRoute = false
    public var hasArrived = false
    public var speed = 0.0
}

/// The navigation state machine. Feed it location fixes; it returns events to act on.
/// Pure value type with no clocks or I/O so every behaviour is testable with simulated drives.
public struct GuidanceEngine: Sendable {
    public private(set) var route: NavRoute
    public private(set) var state = GuidanceState()
    public let config: GuidanceConfig
    public var estimator: any ClipDurationEstimating

    private var earlyDone: [Int: Set<DistanceTier>] = [:]
    private var finalDone: Set<Int> = []
    private var nowDone: Set<Int> = []
    /// When the last spoken prompt is expected to end (fix clock).
    private var speechEnds = -Double.infinity
    private var settleCount = 0
    private var settleStart: Double?
    private var settled = false
    private var slowSince: Double?
    private var offCount = 0
    private var offSince: Double?
    private var heldJumps = 0
    private var lastReroute: Double?
    private var lastFixTime: Double?
    private var startTime: Double?
    private var joinedRoute = false
    private var remainingTimeBase: (distance: Double, seconds: Double)

    public init(route: NavRoute, config: GuidanceConfig = GuidanceConfig(), estimator: any ClipDurationEstimating = DefaultDurationEstimator()) {
        self.route = route
        self.config = config
        self.estimator = estimator
        self.remainingTimeBase = (route.length, route.expectedTravelTime)
        resetProgress()
    }

    private mutating func resetProgress() {
        state = GuidanceState()
        state.upcomingStep = min(1, max(0, route.steps.count - 1))
        state.remainingDistance = route.length
        state.remainingTime = route.expectedTravelTime
        state.distanceToManeuver = route.steps.indices.contains(state.upcomingStep) ? route.steps[state.upcomingStep].maneuverDistance : 0
        earlyDone = [:]; finalDone = []; nowDone = []
        settleCount = 0; settleStart = nil; settled = config.settleFixes == 0; slowSince = nil
        offCount = 0; offSince = nil; joinedRoute = false; heldJumps = 0
        remainingTimeBase = (route.length, route.expectedTravelTime)
    }

    /// Call once when guidance begins.
    public mutating func start(at time: Double) -> [GuidanceEvent] {
        startTime = time
        return [.announce(Announcement(stepIndex: 0, kind: .system, tier: nil, utterance: Utterance(tokens: [.system("starting_route")])))]
    }

    /// Install a new route after `.offRoute` (or a better route). Progress restarts on it.
    public mutating func replaceRoute(_ newRoute: NavRoute, at time: Double) {
        route = newRoute
        resetProgress()
        startTime = time
        lastFixTime = nil
    }

    /// Feed a refreshed traffic-aware remaining time (e.g. a new MKDirections ETA request).
    public mutating func updateRemainingTime(_ seconds: Double) {
        remainingTimeBase = (max(1, state.remainingDistance), seconds)
        state.remainingTime = seconds
    }

    public mutating func update(_ fix: LocationFix) -> [GuidanceEvent] {
        let events = step(fix)
        for case .announce(let a) in events {
            speechEnds = max(speechEnds, fix.timestamp) + estimator.duration(of: a.utterance)
        }
        return events
    }

    private mutating func step(_ fix: LocationFix) -> [GuidanceEvent] {
        guard !state.hasArrived, route.polyline.points.count >= 2 else { return [] }
        if startTime == nil { startTime = fix.timestamp }
        let dt = lastFixTime.map { max(0, fix.timestamp - $0) } ?? 0
        lastFixTime = fix.timestamp
        var events: [GuidanceEvent] = []

        // 1. Snap within a window around current progress.
        let v0 = max(state.speed, fix.speed ?? 0, 15)
        let low = max(0, state.distanceAlong - 60)
        let high = min(route.length, state.distanceAlong + max(600, v0 * dt * 1.5 + 200))
        // Until the heading has settled (start, reroute, parking lot), a wrong-way heading must not pull the
        // snap ahead to the next corner: snap by position alone.
        guard let proj = route.polyline.project(fix.coordinate, window: low...high, course: settled ? fix.course : nil) else { return [] }
        state.snapped = proj.point
        state.distanceFromRoute = proj.distanceFromLine

        // 1b. Arrival by stopping near the destination (parking lots, where the route's last meters are rarely reached).
        let lastIndex = route.steps.count - 1
        let destination = route.polyline.points[route.polyline.points.count - 1]
        let toDestination = Geo.distance(fix.coordinate, destination)
        let slow = (fix.speed ?? state.speed) < config.dwellSpeed
        let nearEnd = state.upcomingStep == lastIndex && toDestination <= config.dwellRadius
        if nearEnd && slow {
            if slowSince == nil { slowSince = fix.timestamp }
        } else {
            slowSince = nil
        }
        if let since = slowSince {
            let held = fix.timestamp - since
            let intoPlace = lastIndex >= 1 && route.steps[lastIndex - 1].maneuver.into != nil
            let offRoad = proj.distanceFromLine >= config.dwellOffRoad
            let byPlace = (intoPlace || offRoad) && held >= config.dwellSeconds
            let byRoad = toDestination <= config.dwellOnRoadRadius && held >= config.dwellOnRoadSeconds
            if byPlace || byRoad {
                var out: [GuidanceEvent] = []
                if !finalDone.contains(lastIndex) {
                    finalDone.insert(lastIndex)
                    out.append(.announce(Announcement(stepIndex: lastIndex, kind: .system, tier: nil, utterance: Utterance(tokens: [.system("arrived")]))))
                }
                state.remainingDistance = 0
                state.hasArrived = true
                return out + [.arrived]
            }
        }

        // 2. Off-route detection. Not while creeping around near the destination: there is nowhere to reroute to.
        let far = proj.distanceFromLine > config.offRouteDistance && !(nearEnd && slow)
        let usable = fix.horizontalAccuracy <= config.maxAccuracyForOffRoute
        if !far && proj.distanceFromLine < 30 { joinedRoute = true }
        let checking = joinedRoute || (fix.timestamp - (startTime ?? fix.timestamp)) >= config.joinGraceSeconds
        if far && usable && checking {
            offCount += 1
            if offSince == nil { offSince = fix.timestamp }
        } else if !far {
            offCount = 0; offSince = nil
            if state.isOffRoute { state.isOffRoute = false }
        }
        // Expected direction = where the route goes next from the snapped point. Using the
        // look-ahead (not just the snapped segment) catches a missed turn: the snap clamps to the
        // corner, and the route's next direction disagrees with the car's heading.
        let expected = proj.distanceAlong + 3 < route.length
            ? route.polyline.bearing(from: proj.distanceAlong, to: min(route.length, proj.distanceAlong + 20))
            : proj.segmentBearing
        let headingBad = fix.course.map { abs(Geo.angleDiff(from: expected, to: $0)) > config.offRouteHeadingDiff } ?? false
        let sustained = offSince.map { fix.timestamp - $0 >= config.offRouteSustainedSeconds } ?? false
        let triggered = (offCount >= config.offRouteConsecutiveFixes && headingBad) || sustained
        if triggered {
            let canAsk = lastReroute.map { fix.timestamp - $0 >= config.rerouteMinInterval } ?? true
            if canAsk {
                if !state.isOffRoute {
                    events.append(.announce(Announcement(stepIndex: state.upcomingStep, kind: .system, tier: nil,
                                                         utterance: Utterance(tokens: [.system("rerouting")]))))
                }
                state.isOffRoute = true
                lastReroute = fix.timestamp
                events.append(.offRoute)
            }
            return events
        }
        if far { return events }   // waiting to confirm; don't advance on a doubtful fix

        // 2b. Hold back an implausible jump ahead (walking), unless it keeps happening.
        if let cap = config.maxForwardJump {
            let allowed = cap + max(state.speed, fix.speed ?? 0) * dt * 2
            if proj.distanceAlong - state.distanceAlong > allowed && heldJumps + 1 < config.jumpConfirmFixes {
                heldJumps += 1
                return events
            }
            heldJumps = 0
        }

        // 3. Progress and speed.
        let along = max(state.distanceAlong, proj.distanceAlong)
        let measured = fix.speed ?? (dt > 0 ? (along - state.distanceAlong) / dt : state.speed)
        state.speed = state.speed == 0 ? measured : 0.6 * state.speed + 0.4 * measured
        state.distanceAlong = along
        state.remainingDistance = max(0, route.length - along)
        if remainingTimeBase.distance > 0 {
            state.remainingTime = remainingTimeBase.seconds * state.remainingDistance / remainingTimeBase.distance
        }

        // 3b. Has the heading settled since the start or the last reroute?
        if !settled {
            let from = settleStart ?? along
            settleStart = from
            if let c = fix.course, (fix.speed ?? state.speed) >= 1 {
                let routeDir = route.polyline.bearing(from: along, to: min(route.length, along + 20))
                settleCount = abs(Geo.angleDiff(from: routeDir, to: c)) <= config.settleHeadingDiff ? settleCount + 1 : 0
            } else {
                settleCount = 0
            }
            if settleCount >= config.settleFixes || along - from >= config.settleDistance { settled = true }
        }

        // 4. Step advance. Maneuvers passed during a GPS gap are skipped silently.
        let last = route.steps.count - 1
        while state.upcomingStep < last,
              route.steps[state.upcomingStep].maneuverDistance + config.stepPassedMargin < along {
            state.upcomingStep += 1
            events.append(.stepAdvanced(state.upcomingStep))
        }

        let u = state.upcomingStep
        guard route.steps.indices.contains(u) else { return events }
        let step = route.steps[u]
        let d = step.maneuverDistance - along
        state.distanceToManeuver = max(0, d)

        // 5. Arrival.
        if u == last && state.remainingDistance <= config.arrivalRadius {
            slowSince = nil
            if !finalDone.contains(u) {
                finalDone.insert(u)
                events.append(.announce(Announcement(stepIndex: u, kind: .final, tier: nil,
                                                     utterance: PhraseComposer.utterance(distance: nil, maneuver: step.maneuver))))
            }
            state.hasArrived = true
            events.append(.arrived)
            return events
        }

        // 6. Announcements for the upcoming maneuver. Never for one already reached,
        // and none until the heading agrees with the route.
        guard d > 5, settled else { return events }
        let v = max(state.speed, 2)
        if finalDone.contains(u) {
            // 6b. The short prompt at the turn: "Turn left.", 3-5 s ahead, in a quiet moment.
            guard let window = config.turnNowLead, !nowDone.contains(u), Self.hasTurnNow(step.maneuver) else { return events }
            let t = d / v
            if t < window.lowerBound { nowDone.insert(u); return events }
            if t <= window.upperBound && fix.timestamp >= speechEnds + config.turnNowGap {
                nowDone.insert(u)
                events.append(.announce(Announcement(stepIndex: u, kind: .now, tier: .now, utterance: PhraseComposer.turnNow(step.maneuver))))
            }
            return events
        }
        let highway = state.speed >= config.highwaySpeed
        let next: Maneuver? = {
            guard u + 1 <= last else { return nil }
            let n = route.steps[u + 1]
            return (n.maneuverDistance - step.maneuverDistance) <= config.chainDistance && n.maneuver.kind != .arrive ? n.maneuver : nil
        }()

        let finalTier = Self.finalTier(forDistance: d, isArrival: step.maneuver.kind == .arrive)
        let finalUtterance = PhraseComposer.utterance(distance: finalTier, maneuver: step.maneuver, then: next)
        let finalDuration = estimator.duration(of: finalUtterance)
        let lead = highway ? config.highwayLeadTime : config.townLeadTime
        let timeTo = d / v

        if timeTo <= finalDuration + lead {
            finalDone.insert(u)
            if finalTier == .now { nowDone.insert(u) }   // the final prompt was already the turn itself
            events.append(.announce(Announcement(stepIndex: u, kind: .final, tier: finalTier, utterance: finalUtterance)))
            if next != nil { earlyDone[u + 1, default: []].formUnion(DistanceTier.allCases) }
            return events
        }

        if step.maneuver.kind != .arrive {
            let tiers = highway ? config.highwayEarlyTiers : config.cityEarlyTiers
            var done = earlyDone[u, default: []]
            for tier in tiers where !done.contains(tier) {
                if d > tier.meters + v * 1.5 { continue }          // not there yet
                let utt = PhraseComposer.utterance(distance: tier, maneuver: step.maneuver)
                // Room: the heads-up must end, with a breath, before the final prompt is due.
                let room = timeTo - estimator.duration(of: utt) - 2 >= finalDuration + lead
                let tooLate = d < tier.meters * 0.75 || !room || (!highway && timeTo < config.cityEarlyMinSeconds)
                done.insert(tier)                                   // spoken now, or it can only get later
                if tooLate { continue }
                events.append(.announce(Announcement(stepIndex: u, kind: .early, tier: tier, utterance: utt)))
                break
            }
            earlyDone[u] = done
        }
        return events
    }

    /// Read-only prediction for Stories: about how many seconds until the next direction is spoken at the
    /// current speed, and what kind of maneuver is next. Never changes guidance; errs early (it counts
    /// both the city and highway heads-ups when the speed is near the highway threshold).
    public func storyWindow() -> StoryGuidanceWindow {
        let last = route.steps.count - 1
        let u = state.upcomingStep
        guard !state.hasArrived, route.steps.indices.contains(u) else {
            return StoryGuidanceWindow(nextDirectionIn: nil, nextManeuverIn: nil, nextManeuverComplex: false,
                                       upcomingStep: u, isOffRoute: state.isOffRoute)
        }
        let v = max(state.speed, 2)
        let nearHighway = state.speed >= config.highwaySpeed * 0.8
        let farFromHighway = state.speed < config.highwaySpeed * 1.2
        var tiers: [DistanceTier] = []
        if nearHighway { tiers += config.highwayEarlyTiers }
        if farFromHighway { tiers += config.cityEarlyTiers }
        let lead = max(config.highwayLeadTime, config.townLeadTime)
        var best = Double.infinity
        for s in u...min(last, u + 4) {
            let step = route.steps[s]
            let d = step.maneuverDistance - state.distanceAlong
            if d / v > best { break }
            if !finalDone.contains(s) {
                let n: Maneuver? = s + 1 <= last ? route.steps[s + 1].maneuver : nil
                let longest = PhraseComposer.utterance(distance: .quarterMile, maneuver: step.maneuver, then: n)
                let trigger = d - v * (estimator.duration(of: longest) + lead)
                best = min(best, max(0, trigger / v))
            } else if let w = config.turnNowLead, !nowDone.contains(s), Self.hasTurnNow(step.maneuver) {
                best = min(best, max(0, (d - v * w.upperBound) / v))
            }
            if step.maneuver.kind != .arrive {
                let done = earlyDone[s, default: []]
                for t in tiers where !done.contains(t) {
                    let trigger = d - t.meters - v * 1.5
                    if trigger < 0 && d < t.meters * 0.75 { continue }   // that heads-up will be skipped
                    best = min(best, max(0, trigger / v))
                }
            }
        }
        let step = route.steps[u]
        let chained = u + 1 <= last && route.steps[u + 1].maneuverDistance - step.maneuverDistance <= config.chainDistance
        let complex: Set<ManeuverKind> = [.exit, .exitLeft, .exitRight, .merge, .roundabout, .keepLeft, .keepRight, .uTurn]
        return StoryGuidanceWindow(
            nextDirectionIn: best.isFinite ? best : nil,
            nextManeuverIn: step.maneuver.kind == .arrive ? nil : max(0, step.maneuverDistance - state.distanceAlong) / v,
            nextManeuverComplex: complex.contains(step.maneuver.kind) || chained,
            upcomingStep: u, isOffRoute: state.isOffRoute)
    }

    /// Distance wording for the final announcement.
    /// Maneuvers that get the short prompt at the turn. Not arrival, start, "continue" or a merge.
    static func hasTurnNow(_ m: Maneuver) -> Bool {
        switch m.kind {
        case .arrive, .depart, .continueStraight, .merge, .unknown: return false
        default: return true
        }
    }

    static func finalTier(forDistance d: Double, isArrival: Bool) -> DistanceTier {
        if isArrival || d < 75 { return .now }
        let options: [DistanceTier] = [.quarterMile, .ft1000, .ft500, .ft300]
        return options.min(by: { abs($0.meters - d) < abs($1.meters - d) })!
    }
}

/// What Stories may know about guidance: a prediction, read from the engine, never written back.
public struct StoryGuidanceWindow: Sendable, Equatable {
    /// Seconds until the next spoken direction (nil when none is left).
    public var nextDirectionIn: Double?
    /// Seconds until the car reaches the next maneuver point (nil at the last step).
    public var nextManeuverIn: Double?
    /// Exit, merge, keep, roundabout, U-turn, or two maneuvers close together.
    public var nextManeuverComplex: Bool
    public var upcomingStep: Int
    public var isOffRoute: Bool
    public init(nextDirectionIn: Double?, nextManeuverIn: Double?, nextManeuverComplex: Bool, upcomingStep: Int, isOffRoute: Bool) {
        self.nextDirectionIn = nextDirectionIn; self.nextManeuverIn = nextManeuverIn
        self.nextManeuverComplex = nextManeuverComplex; self.upcomingStep = upcomingStep; self.isOffRoute = isOffRoute
    }
}
