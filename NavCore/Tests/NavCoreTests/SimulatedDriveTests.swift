import XCTest
@testable import NavCore

/// End-to-end simulated drives. These are the safety tests: every announcement must name the
/// right maneuver on the right side, in order, and never after the maneuver has been reached.
final class SimulatedDriveTests: XCTestCase {

    /// Checks invariants that must hold on every drive.
    func assertInvariants(_ log: DriveLog, route: NavRoute, file: StaticString = #filePath, line: UInt = #line) {
        for e in log.events {
            guard case .announce(let a) = e.event, a.kind != .system else { continue }
            let step = route.steps[a.stepIndex]
            // Never announced after reaching the maneuver point (5 m tolerance).
            if step.maneuver.kind != .arrive {
                XCTAssertLessThan(e.along, step.maneuverDistance - 5, "announced at/after maneuver: \(a.text)", file: file, line: line)
            }
            // The words left/right in the sentence match the maneuver's side.
            let t = a.text.lowercased()
            let first = t.components(separatedBy: ", then")[0]
            if step.maneuver.kind.side == .left { XCTAssertFalse(first.contains("right"), a.text, file: file, line: line) }
            if step.maneuver.kind.side == .right { XCTAssertFalse(first.contains("left"), a.text, file: file, line: line) }
        }
    }

    func testCityDriveAnnouncesEachTurnInOrder() {
        let route = cityRoute()
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 13).fixes())
        let texts = log.maneuverAnnouncements.map(\.text)
        XCTAssertEqual(texts, [
            "In a quarter mile, turn right onto Elm Street.",
            "In 500 feet, turn right onto Elm Street.",
            "Turn right.",
            "In a quarter mile, turn left onto Oak Avenue.",
            "In 500 feet, turn left onto Oak Avenue.",
            "Turn left.",
            "Your destination is on the right.",
        ])
        XCTAssertEqual(log.announcements.first?.text, "Starting route.")
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
        assertInvariants(log, route: route)
    }

    func testBackToBackTurnsAreChained() {
        let route = cityRoute(elmLength: 150)
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 11).fixes())
        let step1 = log.maneuverAnnouncements.filter { $0.stepIndex == 1 && $0.kind == .final }
        XCTAssertEqual(step1.count, 1)
        XCTAssertTrue(step1[0].text.hasSuffix("turn right onto Elm Street, then turn left."), step1[0].text)
        // The left turn gets no early heads-up (it was chained) but still gets its own final.
        let step2 = log.maneuverAnnouncements.filter { $0.stepIndex == 2 }
        XCTAssertEqual(step2.map(\.kind), [.final, .now])   // 1.0.14: the short "Turn left." at the corner
        XCTAssertTrue(step2[0].text.contains("turn left onto Oak Avenue"))
        XCTAssertEqual(log.offRouteCount, 0)
        assertInvariants(log, route: route)
    }

    func testMissedTurnTriggersOffRouteOnce() {
        let route = cityRoute()
        // Car ignores the right turn and keeps going north 400 m.
        let driven = Polyline([Frame.p(0, 0), Frame.p(0, 1200)])
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: driven, speed: 13).fixes())
        XCTAssertGreaterThanOrEqual(log.offRouteCount, 1)
        let firstOff = log.events.first { $0.event == .offRoute }!
        // Must not fire before the car is actually > 50 m past the corner.
        let fixAtOff = DriveSimulator(path: driven, speed: 13).fixes().first { $0.timestamp == firstOff.t }!
        XCTAssertGreaterThan(Geo.distance(fixAtOff.coordinate, Frame.p(0, 800)), 50)
        // And it fires within ~6 s of passing 50 m (3 fixes + margin).
        XCTAssertLessThan(Geo.distance(fixAtOff.coordinate, Frame.p(0, 800)), 50 + 13 * 6)
        // Exactly one "Rerouting." for the episode, and rate limited requests.
        XCTAssertEqual(log.announcements.filter { $0.text == "Rerouting." }.count, 1)
        let offTimes = log.events.filter { $0.event == .offRoute }.map(\.t)
        for (a, b) in zip(offTimes, offTimes.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 15) }
        assertInvariants(log, route: route)
    }

    func testRerouteInstallsNewRouteAndContinues() {
        let route = cityRoute()
        var engine = GuidanceEngine(route: route)
        let driven = DriveSimulator(path: Polyline([Frame.p(0, 0), Frame.p(0, 1000)]), speed: 13).fixes()
        var sawOff = false
        for f in driven {
            if engine.update(f).contains(.offRoute) { sawOff = true; break }
        }
        XCTAssertTrue(sawOff)
        // New route from the car's position: continue north then right onto Pine St.
        let here = engine.state.snapped ?? Frame.p(0, 900)
        let newRoute = NavRoute.build(stepPolylines: [[Frame.p(0, 900), Frame.p(0, 1300)], [Frame.p(0, 1300), Frame.p(600, 1300)], [Frame.p(600, 1300)]],
                                      instructions: ["", "Turn right onto Pine St", "The destination is on your left"],
                                      expectedTravelTime: 90)
        _ = here
        engine.replaceRoute(newRoute, at: 2000)
        XCTAssertFalse(engine.state.isOffRoute)
        let log = drive(&engine, DriveSimulator(path: newRoute.polyline, speed: 13, startTime: 2001).fixes())
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.maneuverAnnouncements.contains { $0.text.contains("turn right onto Pine Street") })
        XCTAssertTrue(log.arrived)
    }

    func testGPSJitterDoesNotCauseOffRouteOrWrongSides() {
        let route = cityRoute()
        for seed in [1, 2, 3, 4, 5] as [UInt64] {
            var engine = GuidanceEngine(route: route)
            let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 13, noiseSigma: 7, seed: seed).fixes())
            XCTAssertEqual(log.offRouteCount, 0, "seed \(seed)")
            let finals = log.maneuverAnnouncements.filter { $0.kind == .final }.map(\.stepIndex)
            XCTAssertEqual(finals, [1, 2, 3], "seed \(seed)")
            XCTAssertTrue(log.arrived, "seed \(seed)")
            assertInvariants(log, route: route)
        }
    }

    func testTunnelGapSkipsPassedManeuverSilently() {
        let route = cityRoute()
        var engine = GuidanceEngine(route: route)
        // No fixes from 600 m to 860 m (20 s at 13 m/s): the right turn at 800 m happens in the gap.
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 13, gap: 600...860).fixes())
        let step1 = log.events.filter {
            if case .announce(let a) = $0.event, a.stepIndex == 1, a.kind != .system { return true } else { return false }
        }
        XCTAssertTrue(step1.allSatisfy { $0.along < 600 }, "nothing about the right turn after the gap")
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.maneuverAnnouncements.contains { $0.stepIndex == 2 && $0.kind == .final })
        XCTAssertTrue(log.arrived)
        assertInvariants(log, route: route)
    }

    func testHighwayExitTiers() {
        let a = Frame.p(0, 0), b = Frame.p(0, 8000)
        let ramp = Geo.destination(from: b, bearing: 25, distance: 400)
        let route = NavRoute.build(stepPolylines: [[a, b], [b, ramp], [ramp]],
                                   instructions: ["Head north on I-93 N", "Take exit 26 toward Storrow Dr", "The destination is on your right"],
                                   expectedTravelTime: 300)
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 30).fixes())
        let exitAnns = log.maneuverAnnouncements.filter { $0.stepIndex == 1 }
        XCTAssertEqual(exitAnns.map(\.kind), [.early, .early, .final, .now])
        XCTAssertEqual(exitAnns.map(\.tier), [.twoMiles, .oneMile, .quarterMile, .now])
        XCTAssertEqual(exitAnns[2].text, "In a quarter mile, take exit 26 toward Storrow Drive.")
        XCTAssertEqual(exitAnns[3].text, "Take exit 26.")
        XCTAssertTrue(exitAnns[2].utterance.tokens.contains(.number(26)))
        XCTAssertEqual(log.offRouteCount, 0)
        assertInvariants(log, route: route)
    }

    func testRoundaboutAndArrivalLeft() {
        let a = Frame.p(0, 0), b = Frame.p(0, 700), c = Frame.p(500, 700)
        let route = NavRoute.build(stepPolylines: [[a, b], [b, c], [c]],
                                   instructions: ["", "At the roundabout, take the 2nd exit onto Concord Ave", "The destination is on your left"],
                                   expectedTravelTime: 100)
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 12).fixes())
        let texts = log.maneuverAnnouncements.map(\.text)
        XCTAssertTrue(texts.contains("In a quarter mile, at the roundabout, take the second exit onto Concord Avenue."), "\(texts)")
        XCTAssertEqual(texts.last, "Your destination is on the left.")
        assertInvariants(log, route: route)
    }

    func testParkingLotStartDoesNotTriggerOffRoute() {
        let route = cityRoute()
        // Car starts 70 m west of the route in a lot, idles 20 s, then joins Main St.
        var fixes: [LocationFix] = (0..<20).map { LocationFix(coordinate: Frame.p(-70, 0), speed: 0, timestamp: 1000 + Double($0)) }
        fixes += DriveSimulator(path: Polyline([Frame.p(-70, 0), Frame.p(0, 10)]), speed: 4, startTime: 1020).fixes()
        fixes += DriveSimulator(path: route.polyline, speed: 13, startTime: 1050).fixes()
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, fixes)
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
    }

    func testRemainingTimeScalesWithProgress() {
        let route = cityRoute()
        var engine = GuidanceEngine(route: route)
        let fixes = DriveSimulator(path: route.polyline, speed: 13).fixes()
        _ = engine.start(at: 1000)
        for f in fixes.prefix(60) { _ = engine.update(f) }
        XCTAssertLessThan(engine.state.remainingTime, 180)
        XCTAssertGreaterThan(engine.state.remainingTime, 0)
        engine.updateRemainingTime(120)
        XCTAssertEqual(engine.state.remainingTime, 120)
    }

    func testBuildFromMapKitStepsComputesManeuverDistances() {
        let route = cityRoute()
        XCTAssertEqual(route.steps.count, 4)
        XCTAssertEqual(route.steps[1].maneuverDistance, 800, accuracy: 1)
        XCTAssertEqual(route.steps[2].maneuverDistance, 1400, accuracy: 1)
        XCTAssertEqual(route.steps[3].maneuverDistance, route.length, accuracy: 0.01)
        XCTAssertEqual(route.steps[1].turnAngle ?? 0, 90, accuracy: 3)
        XCTAssertEqual(route.steps[2].turnAngle ?? 0, -90, accuracy: 3)
    }
}
