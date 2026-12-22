import XCTest
@testable import NavCore

/// MapKit's step convention, as measured on real Boston routes (2026-12-23, screenshot job route dumps):
/// each MKRoute.Step's polyline is the road LEADING UP TO that step's maneuver; the maneuver is at the
/// polyline's end. Example: "Turn right onto Berkeley St" came with 839 m of Beacon St heading WSW,
/// and the next step's 62 m heading NNW was Berkeley St itself.
///
/// These fixtures are synthetic routes with the same shapes (no Apple map data in the repo).
final class MapKitStepsTests: XCTestCase {

    /// Like the real drive to Fenway: west on Beacon St, right onto Berkeley St (north), then
    /// a later "Turn right onto Beacon St" / "Turn left onto Brookline Ave" pair.
    ///   start (0,0) west 800 m -> right (north) 60 m -> left (west) 1400 m -> south 180 m ->
    ///   right (WSW, bearing 251) 376 m -> left (SW, bearing 214) 299 m -> destination.
    func fenwayLikeSteps() -> (polylines: [[Coordinate]], instructions: [String], corners: [Coordinate]) {
        let s = Frame.p(0, 0)
        let berkeley = Frame.p(-800, 0)
        let storrow = Frame.p(-800, 60)
        let charlesgate = Frame.p(-2200, 60)
        let beacon = Frame.p(-2200, -120)
        let brookline = Geo.destination(from: beacon, bearing: 251, distance: 376)
        let dest = Geo.destination(from: brookline, bearing: 214, distance: 299)
        let polylines: [[Coordinate]] = [
            [s],                      // ""                                (start)
            [s, berkeley],            // "Turn right onto Berkeley St"     (approach on Beacon St)
            [berkeley, storrow],      // "Turn left onto Storrow Dr"       (approach on Berkeley St)
            [storrow, charlesgate],   // "Turn left onto Charlesgate W"    (approach on Storrow Dr)
            [charlesgate, beacon],    // "Turn right onto Beacon St"       (approach on Charlesgate W)
            [beacon, brookline],      // "Turn left onto Brookline Ave"    (approach on Beacon St)
            [brookline, dest],        // "The destination is on your left" (Brookline Ave)
        ]
        let instructions = ["", "Turn right onto Berkeley St", "Turn left onto Storrow Dr", "Turn left onto Charlesgate W",
                            "Turn right onto Beacon St", "Turn left onto Brookline Ave", "The destination is on your left"]
        return (polylines, instructions, [berkeley, storrow, charlesgate, beacon, brookline])
    }

    func testEachManeuverIsAtTheEndOfItsStep() {
        let f = fenwayLikeSteps()
        let route = NavRoute.fromMapKit(stepPolylines: f.polylines, instructions: f.instructions, expectedTravelTime: 600)
        XCTAssertEqual(route.steps.count, 7)
        XCTAssertEqual(route.steps[0].maneuverDistance, 0, accuracy: 0.5)
        var along = 0.0
        for i in 1...5 {
            along += Polyline(f.polylines[i]).length
            XCTAssertEqual(route.steps[i].maneuverDistance, along, accuracy: 1, f.instructions[i])
            XCTAssertLessThan(Geo.distance(route.polyline.coordinate(at: route.steps[i].maneuverDistance), f.corners[i - 1]), 2, f.instructions[i])
        }
        XCTAssertEqual(route.steps[6].maneuverDistance, route.length, accuracy: 0.01)
    }

    func testSidesMatchTheTextWithNoCorrections() {
        let f = fenwayLikeSteps()
        let route = NavRoute.fromMapKit(stepPolylines: f.polylines, instructions: f.instructions, expectedTravelTime: 600)
        XCTAssertEqual(route.steps.map(\.maneuver.kind),
                       [.depart, .turnRight, .turnLeft, .turnLeft, .turnRight, .turnLeft, .arrive])
        XCTAssertFalse(route.steps.contains { $0.sideDisagreement }, "the geometry must agree with Apple's text")
        XCTAssertFalse(route.steps.contains { $0.usedAngleFallback })
        XCTAssertEqual(route.steps[1].turnAngle ?? 0, 90, accuracy: 3)    // right onto Berkeley
        XCTAssertEqual(route.steps[4].turnAngle ?? 0, 71, accuracy: 3)    // right onto Beacon (180 -> 251)
        XCTAssertEqual(route.steps[5].turnAngle ?? 0, -37, accuracy: 3)   // left onto Brookline (251 -> 214)
    }

    /// The bug as shipped: reading these steps with the old convention puts "Turn left onto
    /// Brookline Ave" at the Beacon St corner and flips it to the right.
    func testOldConventionWouldHaveFlippedBrooklineAve() {
        let f = fenwayLikeSteps()
        let wrong = NavRoute.build(stepPolylines: f.polylines, instructions: f.instructions, expectedTravelTime: 600)
        XCTAssertEqual(wrong.steps[5].maneuver.kind, .turnRight)
        XCTAssertTrue(wrong.steps[5].sideDisagreement)
    }

    func testDriveAnnouncesEveryTurnBeforeItsOwnCornerOnTheRightSide() {
        let f = fenwayLikeSteps()
        let route = NavRoute.fromMapKit(stepPolylines: f.polylines, instructions: f.instructions, expectedTravelTime: 600)
        var engine = GuidanceEngine(route: route)
        let log = drive(&engine, DriveSimulator(path: route.polyline, speed: 11).fixes())
        let finals = log.events.compactMap { e -> (Double, Announcement)? in
            if case .announce(let a) = e.event, a.kind == .final { return (e.along, a) } else { return nil }
        }
        XCTAssertEqual(finals.map(\.1.stepIndex), [1, 2, 3, 4, 5, 6])
        for (along, a) in finals where a.stepIndex < 6 {
            let corner = route.steps[a.stepIndex].maneuverDistance
            XCTAssertLessThan(along, corner - 5, a.text)
            XCTAssertGreaterThan(along, corner - 250, "said too early: \(a.text)")
            // Only this turn's own clause: ", then turn left" names the next turn's side.
            let own = a.text.lowercased().components(separatedBy: ", then")[0]
            let side = route.steps[a.stepIndex].maneuver.kind.side
            if side == .left { XCTAssertFalse(own.contains("right"), a.text) }
            if side == .right { XCTAssertFalse(own.contains("left"), a.text) }
        }
        XCTAssertTrue(finals.contains { $0.1.text.contains("turn left onto Brookline Avenue") })
        // Berkeley and Storrow are 60 m apart, so they're said together, sides in order.
        XCTAssertTrue(finals.contains { $0.1.text.hasSuffix("turn right onto Berkeley Street, then turn left.") })
        XCTAssertEqual(log.offRouteCount, 0)
        XCTAssertTrue(log.arrived)
    }

    /// Like the real walk across Boston Common: Apple's walking wording, same step convention.
    func testWalkingWordingAndPositions() {
        let s = Frame.p(0, 0)
        let a = Geo.destination(from: s, bearing: 252, distance: 287)
        let b = Geo.destination(from: a, bearing: 182, distance: 117)
        let c = Geo.destination(from: b, bearing: 212, distance: 89)
        let d = Geo.destination(from: c, bearing: 174, distance: 48)
        let e = Geo.destination(from: d, bearing: 250, distance: 600)
        let g = Geo.destination(from: e, bearing: 250, distance: 300)
        let polylines: [[Coordinate]] = [[s], [s, a], [a, b], [b, c], [c, d], [d, e], [e, g]]
        let instructions = ["Proceed to the route", "Take a left", "Take a slight right turn", "Take a slight left turn",
                            "Take a right onto Boylston St", "Walk over the bridge, Boylston St", "The destination is on your left"]
        let route = NavRoute.fromMapKit(stepPolylines: polylines, instructions: instructions, expectedTravelTime: 1200)
        // 252 -> 182 is a left; 182 -> 212 a slight right; 212 -> 174 a slight left; 174 -> 250 a right.
        XCTAssertEqual(route.steps.map(\.maneuver.kind),
                       [.depart, .turnLeft, .slightRight, .slightLeft, .turnRight, .continueStraight, .arrive])
        XCTAssertFalse(route.steps.contains { $0.sideDisagreement })
        XCTAssertFalse(route.steps.contains { $0.usedAngleFallback })
        XCTAssertEqual(route.steps[4].maneuver.street, "Boylston St")
        XCTAssertEqual(route.steps[4].maneuverDistance, 287 + 117 + 89 + 48, accuracy: 1)
    }

    func testShortRoutes() {
        let a = Frame.p(0, 0), b = Frame.p(0, 300)
        let two = NavRoute.fromMapKit(stepPolylines: [[a], [a, b]], instructions: ["", "The destination is on your right"], expectedTravelTime: 60)
        XCTAssertEqual(two.steps.map(\.maneuver.kind), [.depart, .arrive])
        XCTAssertEqual(two.length, 300, accuracy: 1)
        XCTAssertEqual(two.steps[1].maneuverDistance, two.length, accuracy: 0.01)
        let one = NavRoute.fromMapKit(stepPolylines: [[a, b]], instructions: ["The destination is on your right"], expectedTravelTime: 60)
        XCTAssertEqual(one.steps.count, 1)
    }
}
