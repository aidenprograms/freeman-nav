import XCTest
@testable import NavCore

/// From Aiden's drives on 2026-12-20, 23 and 24 (debug log, street names and places removed):
/// missing quarter-mile warnings at town speeds, no prompt at the turn, the parking lot turn,
/// "W IL-999", arrival in a parking lot, and prompts right after a reroute.
final class PromptFixTests: XCTestCase {
    let mph = 0.44704

    /// 3 km straight north, then a left turn, then 800 m to the destination.
    func longThenLeft() -> NavRoute {
        NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 3000)], [Frame.p(0, 3000), Frame.p(-800, 3000)], [Frame.p(-800, 3000)]],
                       instructions: ["", "Turn left onto Oak St", "The destination is on your right"], expectedTravelTime: 300)
    }

    // MARK: quarter-mile warning (Dec 23, 22:57 and 23:56: none at about 35-45 mph)

    func testOneEarlyWarningAtEveryTownSpeed() {
        for s in [25.0, 30, 35, 40, 45, 48] {
            var e = GuidanceEngine(route: longThenLeft())
            let log = drive(&e, DriveSimulator(path: longThenLeft().polyline, speed: s * mph).fixes())
            let early = log.announcements.filter { $0.stepIndex == 1 && $0.kind == .early }
            XCTAssertEqual(early.count, 1, "\(Int(s)) mph: \(log.announcements.map(\.text))")
            XCTAssertEqual(early.first?.tier, .quarterMile, "\(Int(s)) mph")
        }
    }

    func testEarlyWarningEndsBeforeTheFinalPromptStarts() {
        for s in [25.0, 35, 48] {
            let route = longThenLeft()
            var e = GuidanceEngine(route: route)
            let log = drive(&e, DriveSimulator(path: route.polyline, speed: s * mph).fixes())
            let est = DefaultDurationEstimator()
            var lastEnd = -Double.infinity
            for ev in log.events {
                guard case .announce(let a) = ev.event, a.kind != .system else { continue }
                XCTAssertGreaterThanOrEqual(ev.t, lastEnd, "\(Int(s)) mph: '\(a.text)' would talk over the prompt before it")
                lastEnd = ev.t + est.duration(of: a.utterance)
            }
        }
    }

    // MARK: a short prompt at the turn (Dec 20 22:50:56 and Dec 24 00:00:32: last prompt "In 500 feet", missed turn)

    func testShortPromptJustBeforeTheTurn() {
        for s in [25.0, 30, 40] {
            let route = longThenLeft()
            var e = GuidanceEngine(route: route)
            let log = drive(&e, DriveSimulator(path: route.polyline, speed: s * mph).fixes())
            let now = log.events.compactMap { ev -> (Double, Announcement)? in
                if case .announce(let a) = ev.event, a.kind == .now, a.stepIndex == 1 { return (ev.along, a) } else { return nil }
            }
            XCTAssertEqual(now.count, 1, "\(Int(s)) mph: \(log.announcements.map(\.text))")
            guard let (along, a) = now.first else { continue }
            XCTAssertEqual(a.text, "Turn left.")
            let seconds = (route.steps[1].maneuverDistance - along) / (s * mph)
            XCTAssertGreaterThanOrEqual(seconds, 2.5, "\(Int(s)) mph: too late (\(seconds) s)")
            XCTAssertLessThanOrEqual(seconds, 5.5, "\(Int(s)) mph: too early (\(seconds) s)")
        }
    }

    func testNoShortPromptWhileTheLastOneIsStillPlaying() {
        // Two turns 120 m apart: the first one's prompt is chained ("..., then turn right") and still playing near the corner.
        let route = NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 1500)], [Frame.p(0, 1500), Frame.p(-120, 1500)],
                                                   [Frame.p(-120, 1500), Frame.p(-120, 2200)], [Frame.p(-120, 2200)]],
                                   instructions: ["", "Turn left onto Oak St", "Turn right onto Elm St", "The destination is on your right"],
                                   expectedTravelTime: 300)
        var e = GuidanceEngine(route: route)
        let log = drive(&e, DriveSimulator(path: route.polyline, speed: 30 * mph).fixes())
        let est = DefaultDurationEstimator()
        var lastEnd = -Double.infinity
        for ev in log.events {
            guard case .announce(let a) = ev.event, a.kind != .system else { continue }
            if a.kind == .now { XCTAssertGreaterThanOrEqual(ev.t, lastEnd + 1, "'\(a.text)' started while the last prompt was playing or had just ended") }
            lastEnd = ev.t + est.duration(of: a.utterance)
        }
    }

    func testNoShortPromptOnFoot() {
        let route = longThenLeft()
        var e = GuidanceEngine(route: route, config: .walking)
        let log = drive(&e, DriveSimulator(path: route.polyline, speed: 1.4).fixes())
        XCTAssertFalse(log.announcements.contains { $0.kind == .now })
    }

    // MARK: "turn left into the parking lot" (Dec 23, 22:57: said as "turn left")

    func testParkingLotTurnIsSpokenWithThePlace() {
        let r = InstructionParser.parse("Turn left into the parking lot", turnAngle: -86, isFirst: false, isLast: false)
        XCTAssertEqual(r.maneuver.kind, .turnLeft)
        XCTAssertEqual(r.maneuver.into, "the parking lot")
        XCTAssertEqual(PhraseComposer.utterance(distance: .ft500, maneuver: r.maneuver).text, "In 500 feet, turn left into the parking lot.")
        // A voice pack says "turn left" itself and the place in the iPhone voice, even with street names turned off.
        var pack = VoicePackManifest(format: 1, clips: [:])
        for t in PhraseBank.allFixedTokens { pack.clips[t.key] = VoicePackManifest.Clip(file: "\(t.key).m4a", duration: 0.5) }
        let plan = pack.plan(for: PhraseComposer.utterance(distance: nil, maneuver: r.maneuver), streets: .leaveOut)
        XCTAssertEqual(plan?.parts.count, 2)
        XCTAssertEqual(PhraseBank.allFixedTokens.count, 244, "the recorded phrase list must not change")
    }

    // MARK: "W IL-999" (Dec 20, 22:53: "West Il-999")

    func testDirectionBeforeARouteNumber() {
        XCTAssertEqual(StreetNormalizer.normalize("W IL-999"), "west route 999")
        XCTAssertEqual(StreetNormalizer.normalize("E US -912"), "east u.s. 912")
        XCTAssertEqual(StreetNormalizer.normalize("N I-919"), "north interstate 919")
        XCTAssertEqual(StreetNormalizer.normalize("IL-998"), "route 998")
        XCTAssertEqual(StreetNormalizer.normalize("W Main St"), "west main street")
        XCTAssertEqual(PhraseComposer.utterance(distance: .ft300, maneuver: Maneuver(kind: .turnLeft, street: "W IL-999")).text,
                       "In 300 feet, turn left onto West Route 999.")
    }

    // MARK: arrival in a parking lot (Dec 23: never arrived; Dec 24: arrived 3 minutes late)

    /// A road, a left into a lot, and 180 m across the lot to the destination.
    func lotRoute() -> NavRoute {
        NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 2000)], [Frame.p(0, 2000), Frame.p(-120, 2000), Frame.p(-120, 2180)], [Frame.p(-120, 2180)]],
                       instructions: ["", "Turn left into the parking lot", "Arrive at the destination"], expectedTravelTime: 200)
    }

    func fixes(along path: [(Coordinate, Double)], from t0: Double) -> [LocationFix] {
        var t = t0
        return path.map { c, v in defer { t += 1 }; return LocationFix(coordinate: c, course: nil, speed: v, timestamp: t) }
    }

    func testParkedInTheLotShortOfTheRouteEndArrives() {
        let route = lotRoute()
        var e = GuidanceEngine(route: route)
        var all = DriveSimulator(path: Polyline([Frame.p(0, 0), Frame.p(0, 2000), Frame.p(-120, 2000), Frame.p(-120, 2110)]),
                                 speed: 8).fixes().dropLast()   // stops 70 m short of the route's end
        // Pulls into a space 15 m off the line and stays.
        let t = (all.last?.timestamp ?? 0) + 1
        all += fixes(along: (0..<20).map { _ in (Frame.p(-105, 2112), 0.0) }, from: t)
        let log = drive(&e, Array(all))
        XCTAssertTrue(log.arrived)
        XCTAssertEqual(log.offRouteCount, 0)
        if let arrivedAt = log.events.first(where: { $0.event == .arrived })?.t {
            XCTAssertLessThanOrEqual(arrivedAt - t, 10, "arrival took \(arrivedAt - t) s after parking")
        }
    }

    func testRedLightBeforeTheDestinationIsNotArrival() {
        // Long last street: stopped on the road 90 m before the end for 60 s, then drives on to the end.
        let route = longThenLeft()
        var e = GuidanceEngine(route: route)
        let path = route.polyline
        let stop = path.length - 90
        var fx: [LocationFix] = []
        var d = 0.0, t = 1000.0
        while d < stop { fx.append(LocationFix(coordinate: path.coordinate(at: d), course: path.bearing(from: max(0, d - 2), to: d + 2), speed: 12, timestamp: t)); d += 12; t += 1 }
        for _ in 0..<60 { fx.append(LocationFix(coordinate: path.coordinate(at: stop), course: nil, speed: 0, timestamp: t)); t += 1 }
        let log1 = drive(&e, fx)
        XCTAssertFalse(log1.arrived, "a red light 90 m before the destination is not arrival")
    }

    func testDrivingPastAtSpeedDoesNotArriveEarly() {
        // Passing within 60 m of the end at 25 mph on the road must not count as stopping there.
        let route = longThenLeft()
        var e = GuidanceEngine(route: route)
        let path = route.polyline
        var fx: [LocationFix] = []
        var d = 0.0, t = 1000.0
        while d < path.length - 40 { fx.append(LocationFix(coordinate: path.coordinate(at: d), course: path.bearing(from: max(0, d - 2), to: d + 2), speed: 11, timestamp: t)); d += 11; t += 1 }
        let log = drive(&e, fx)
        XCTAssertFalse(log.arrived)
    }

    // MARK: right after a reroute or in a lot: wait for a steady heading (Dec 20, 22:52:38)

    func testNoTurnPromptUntilTheHeadingSettlesAfterAReroute() {
        // New route: 60 m north, then a right turn. The car is still pointing south (just turned around in a lot).
        let route = NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 60)], [Frame.p(0, 60), Frame.p(400, 60)], [Frame.p(400, 60)]],
                                   instructions: ["", "Turn right onto Elm St", "The destination is on your right"], expectedTravelTime: 60)
        var e = GuidanceEngine(route: route)
        _ = e.start(at: 0)
        var said: [Announcement] = []
        for (i, course) in [180.0, 170, 150].enumerated() {   // pointing the wrong way at lot speed (13 mph)
            for ev in e.update(LocationFix(coordinate: Frame.p(0, 20), course: course, speed: 6, timestamp: Double(i))) {
                if case .announce(let a) = ev, a.kind != .system { said.append(a) }
            }
        }
        XCTAssertTrue(said.isEmpty, "spoke before the heading settled: \(said.map(\.text))")
        for (i, y) in stride(from: 22.0, through: 56, by: 3).enumerated() {   // now driving north along the route, slowly
            for ev in e.update(LocationFix(coordinate: Frame.p(0, y), course: 0, speed: 3, timestamp: 3 + Double(i))) {
                if case .announce(let a) = ev, a.kind != .system { said.append(a) }
            }
        }
        XCTAssertTrue(said.contains { $0.stepIndex == 1 && $0.text.lowercased().contains("turn right") }, "never told about the turn: \(said.map(\.text))")
    }

    func testAMissedTurnStillReroutesAsSoonAsBefore() {
        // Same as the existing missed-turn test: the heading rule must never delay a reroute.
        let route = cityRoute()
        var e = GuidanceEngine(route: route)
        let wrong = Polyline([Frame.p(0, 0), Frame.p(0, 800), Frame.p(0, 1400)])
        let log = drive(&e, DriveSimulator(path: wrong, speed: 13).fixes())
        let first = log.events.first { $0.event == .offRoute }
        guard let first else { return XCTFail("never rerouted") }
        XCTAssertLessThanOrEqual(first.along, 800 + 15 + 1, "rerouted later than before")
        XCTAssertLessThanOrEqual(first.t - 1000, (800 + 50) / 13 + 12, "rerouted later than before")
    }

    // MARK: Stories and gas stay quiet for the new prompt

    func testQuietWindowCountsTheShortPrompt() {
        let route = longThenLeft()
        var e = GuidanceEngine(route: route)
        _ = e.start(at: 1000)
        var sawFinal = false
        for f in DriveSimulator(path: route.polyline, speed: 13).fixes() {
            let evs = e.update(f)
            if evs.contains(where: { if case .announce(let a) = $0 { return a.kind == .final } else { return false } }) { sawFinal = true; continue }
            if sawFinal, e.state.upcomingStep == 1 {
                let w = e.storyWindow()
                XCTAssertNotNil(w.nextDirectionIn, "after the 500-foot prompt the turn prompt is still to come")
                XCTAssertLessThanOrEqual(w.nextDirectionIn ?? .infinity, e.state.distanceToManeuver / 13)
                break
            }
        }
        XCTAssertTrue(sawFinal)
    }
}
