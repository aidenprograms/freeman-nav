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
    /// The city quarter-mile heads-up is given only if the turn is more than this many seconds away.
    public var cityEarlyMinSeconds = 30.0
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
        // Near a corner, one noisy fix can sit closer to the next street than to this one.
        c.maxForwardJump = 20
        return c
    }
}

public enum AnnouncementKind: String, Sendable, Equatable { case early, final, system }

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
        earlyDone = [:]; finalDone = []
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
        guard !state.hasArrived, route.polyline.points.count >= 2 else { return [] }
        if startTime == nil { startTime = fix.timestamp }
        let dt = lastFixTime.map { max(0, fix.timestamp - $0) } ?? 0
        lastFixTime = fix.timestamp
        var events: [GuidanceEvent] = []

        // 1. Snap within a window around current progress.
        let v0 = max(state.speed, fix.speed ?? 0, 15)
        let low = max(0, state.distanceAlong - 60)
        let high = min(route.length, state.distanceAlong + max(600, v0 * dt * 1.5 + 200))
        guard let proj = route.polyline.project(fix.coordinate, window: low...high, course: fix.course) else { return [] }
        state.snapped = proj.point
        state.distanceFromRoute = proj.distanceFromLine

        // 2. Off-route detection.
        let far = proj.distanceFromLine > config.offRouteDistance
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
            if !finalDone.contains(u) {
                finalDone.insert(u)
                events.append(.announce(Announcement(stepIndex: u, kind: .final, tier: nil,
                                                     utterance: PhraseComposer.utterance(distance: nil, maneuver: step.maneuver))))
            }
            state.hasArrived = true
            events.append(.arrived)
            return events
        }

        // 6. Announcements for the upcoming maneuver. Never for one already reached.
        guard d > 5, !finalDone.contains(u) else { return events }
        let v = max(state.speed, 2)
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
            events.append(.announce(Announcement(stepIndex: u, kind: .final, tier: finalTier, utterance: finalUtterance)))
            if next != nil { earlyDone[u + 1, default: []].formUnion(DistanceTier.allCases) }
            return events
        }

        if step.maneuver.kind != .arrive {
            let tiers = highway ? config.highwayEarlyTiers : config.cityEarlyTiers
            var done = earlyDone[u, default: []]
            for tier in tiers where !done.contains(tier) {
                if d > tier.meters + v * 1.5 { continue }          // not there yet
                done.insert(tier)                                   // reached or passed this tier
                guard d >= tier.meters * 0.75 else { continue }     // too late for this one
                if !highway && timeTo < config.cityEarlyMinSeconds { continue }
                if timeTo < finalDuration + lead + 8 { continue }   // final is about to play anyway
                let utt = PhraseComposer.utterance(distance: tier, maneuver: step.maneuver)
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
