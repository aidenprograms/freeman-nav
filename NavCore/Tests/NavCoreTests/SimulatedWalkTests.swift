import XCTest
@testable import NavCore

/// Simulated walks with the walking settings. Same safety rules as driving: right side, right
/// order, never after the corner. Walking adds: no highway tiers, the turn is said close to the
/// corner, slow speeds and noisy headings don't trigger rerouting.
final class SimulatedWalkTests: XCTestCase {

    /// North 300 m on Main St, right onto Elm St 200 m, left onto Oak Ave 150 m, destination on the right.
    func walkRoute() -> NavRoute {
        let a = Frame.p(0, 0), b = Frame.p(0, 300), c = Frame.p(200, 300), d = Frame.p(200, 450)
        return NavRoute.build(stepPolylines: [[a, b], [b, c], [c, d], [d]],
                              instructions: ["", "Turn right onto Elm St", "Turn left onto Oak Ave", "The destination is on your right"],
                              expectedTravelTime: 480)
    }

    func walk(_ route: NavRoute, fixes: [LocationFix]) -> DriveLog {
        var engine = GuidanceEngine(route: route, config: .walking)
        return drive(&engine, fixes)
    }

    func assertSafe(_ log: DriveLog, route: NavRoute, file: StaticString = #filePath, line: UInt = #line) {
        for e in log.events {
            guard case .announce(let a) = e.event, a.kind != .system else { continue }
            let step = route.steps[a.stepIndex]
            if step.maneuver.kind != .arrive {
                XCTAssertLessThan(e.along, step.maneuverDistance - 5, "announced at/after the corner: \(a.text)", file: file, line: line)
            }
            let first = a.text.lowercased().components(separatedBy: ", then")[0]
            if step.maneuver.kind.side == .left { XCTAssertFalse(first.contains("right"), a.text, file: file, line: line) }
            if step.maneuver.kind.side == .right { XCTAssertFalse(first.contains("left"), a.text, file: file, line: line) }
        }
    }

    func testWalkAnnouncesEachTurnInOrder() {
        let route = walkRoute()
        let log = walk(route, fixes: DriveSimulator(path: route.polyline, speed: 1.4).fixes())
        XCTAssertEqual(log.maneuverAnnouncements.map(\.text), [
            "In 300 feet, turn right onto Elm Street.",
            "Turn right onto Elm Street.",
            "In 300 feet, turn left onto Oak Avenue.",
            "Turn left onto Oak Avenue.",
            "Your destination is on the right.",
        ])
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
        assertSafe(log, route: route)
    }

    func testTurnIsSaidCloseToTheCorner() {
        let route = walkRoute()
        let log = walk(route, fixes: DriveSimulator(path: route.polyline, speed: 1.4).fixes())
        for e in log.events {
            guard case .announce(let a) = e.event, a.kind == .final, route.steps[a.stepIndex].maneuver.kind != .arrive else { continue }
            let before = route.steps[a.stepIndex].maneuverDistance - e.along
            XCTAssertGreaterThan(before, 8, a.text)
            XCTAssertLessThan(before, 35, a.text)
        }
    }

    func testNoMilesOrHighwayTiersEvenWhenRunning() {
        // A long straight leg, covered at a run (4 m/s), still gets only "In 300 feet".
        let a = Frame.p(0, 0), b = Frame.p(0, 3000), c = Frame.p(-300, 3000)   // north, then left (west)
        let route = NavRoute.build(stepPolylines: [[a, b], [b, c], [c]],
                                   instructions: ["", "Turn left onto Elm St", "The destination is on your left"],
                                   expectedTravelTime: 2400)
        let log = walk(route, fixes: DriveSimulator(path: route.polyline, speed: 4).fixes())
        let early = log.maneuverAnnouncements.filter { $0.kind == .early }
        XCTAssertEqual(early.map(\.tier), [.ft300])
        XCTAssertFalse(log.announcements.contains { $0.text.contains("mile") })
        // The text says left and the road goes left: every call must say left.
        XCTAssertTrue(log.maneuverAnnouncements.filter { $0.stepIndex == 1 }.allSatisfy { $0.text.contains("left") && !$0.text.contains("right") })
    }

    func testJitterAndNoHeadingDoNotReroute() {
        let route = walkRoute()
        for seed in UInt64(1)...20 {   // seed 4 once jumped past a corner (2026-12-22)
            // Phones often report no course at walking speed.
            let fixes = DriveSimulator(path: route.polyline, speed: 1.3, noiseSigma: 8, seed: seed).fixes()
                .map { f -> LocationFix in var f = f; f.course = nil; return f }
            let log = walk(route, fixes: fixes)
            XCTAssertEqual(log.offRouteCount, 0, "seed \(seed)")
            XCTAssertEqual(log.maneuverAnnouncements.filter { $0.kind == .final }.map(\.stepIndex), [1, 2, 3], "seed \(seed)")
            XCTAssertTrue(log.arrived, "seed \(seed)")
            assertSafe(log, route: route)
        }
    }

    func testGPSGapSkipsTheCornerSilently() {
        let route = walkRoute()
        // No fixes from 250 m to 350 m along: the first corner (at 300 m) is passed unseen.
        let log = walk(route, fixes: DriveSimulator(path: route.polyline, speed: 1.4, gap: 250...350).fixes())
        XCTAssertFalse(log.maneuverAnnouncements.contains { $0.stepIndex == 1 && $0.kind == .final })
        XCTAssertEqual(log.maneuverAnnouncements.filter { $0.kind == .final }.map(\.stepIndex), [2, 3])
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
        assertSafe(log, route: route)
    }

    func testDrivingNeverHoldsBackJumps() {
        XCTAssertNil(GuidanceConfig().maxForwardJump)
        XCTAssertEqual(GuidanceConfig.walking.maxForwardJump, 20)
    }

    func testWaitingAtACrosswalkSaysNothingTwice() {
        let route = walkRoute()
        var fixes = DriveSimulator(path: Polyline([Frame.p(0, 0), Frame.p(0, 280)]), speed: 1.4).fixes()
        fixes.removeLast()
        // Stand 20 m before the corner for a minute, then finish the walk.
        let t0 = fixes.last!.timestamp
        for i in 1...60 { fixes.append(LocationFix(coordinate: Frame.p(0, 280), course: nil, speed: 0, horizontalAccuracy: 8, timestamp: t0 + Double(i))) }
        let rest = Polyline([Frame.p(0, 280), Frame.p(0, 300), Frame.p(200, 300), Frame.p(200, 450)])
        fixes += DriveSimulator(path: rest, speed: 1.4, startTime: t0 + 61).fixes()
        let log = walk(route, fixes: fixes)
        let texts = log.maneuverAnnouncements.map(\.text)
        XCTAssertEqual(texts.count, Set(texts).count, "\(texts)")
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
        assertSafe(log, route: route)
    }

    func testWrongWayOnFootReroutesOnce() {
        let route = walkRoute()
        // Keeps walking north past Elm St, with no course reported.
        let fixes = DriveSimulator(path: Polyline([Frame.p(0, 0), Frame.p(0, 450)]), speed: 1.4).fixes()
            .map { f -> LocationFix in var f = f; f.course = nil; return f }
        let log = walk(route, fixes: fixes)
        XCTAssertGreaterThanOrEqual(log.offRouteCount, 1)
        XCTAssertEqual(log.announcements.filter { $0.text == "Rerouting." }.count, 1)
        let first = log.events.first { $0.event == .offRoute }!
        let at = fixes.first { $0.timestamp == first.t }!
        let past = Geo.distance(at.coordinate, Frame.p(0, 300))
        XCTAssertGreaterThan(past, 35)
        XCTAssertLessThan(past, 35 + 1.4 * 20)
    }

    func testDrivingSettingsAreUnchanged() {
        let c = GuidanceConfig()
        XCTAssertEqual(c.cityEarlyTiers, [.quarterMile])
        XCTAssertEqual(c.highwayEarlyTiers, [.twoMiles, .oneMile, .quarterMile])
        XCTAssertEqual(c.offRouteDistance, 50)
        XCTAssertEqual(c.arrivalRadius, 25)
    }
}
