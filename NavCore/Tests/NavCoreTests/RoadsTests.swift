import XCTest
@testable import NavCore

/// Builds road segments for a straight way through the given points.
func way(_ id: Int64, _ pts: [Coordinate], nodeBase: Int64, highway: String = "secondary", oneway: Bool = false,
         name: String? = nil, fwdMph: Double? = nil, bwdMph: Double? = nil,
         lanesFwdOnLast: String? = nil, lanesBwdOnFirst: String? = nil) -> [RoadSegment] {
    var out: [RoadSegment] = []
    for i in 0..<(pts.count - 1) {
        out.append(RoadSegment(id: id * 1000 + Int64(i), wayId: id, startNode: nodeBase + Int64(i), endNode: nodeBase + Int64(i + 1),
                               a: pts[i], b: pts[i + 1], highway: highway, oneway: oneway, name: name,
                               maxspeedForwardMph: fwdMph, maxspeedBackwardMph: bwdMph,
                               turnLanesForward: i == pts.count - 2 ? lanesFwdOnLast : nil,
                               turnLanesBackward: i == 0 ? lanesBwdOnFirst : nil))
    }
    return out
}

func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, every: Double = 100) -> [Coordinate] {
    let n = max(1, Int((hypot(x1 - x0, y1 - y0) / every).rounded()))
    return (0...n).map { Frame.p(x0 + (x1 - x0) * Double($0) / Double(n), y0 + (y1 - y0) * Double($0) / Double(n)) }
}

final class RoadsTests: XCTestCase {

    /// Main St (north, nodes 100...) meets Elm St (east, nodes from the Main/Elm corner) at (0,800).
    func cityRoads(mainLanes: String? = "left|through|through;right") -> InMemoryRoadSource {
        var main = way(1, line(0, 0, 0, 800), nodeBase: 100, name: "Main Street", fwdMph: 30, bwdMph: 35, lanesFwdOnLast: mainLanes)
        let mainEnd = main.last!.endNode
        var elm = way(2, line(0, 800, 600, 800), nodeBase: 200, highway: "residential", name: "Elm Street")
        elm[0].startNode = mainEnd
        let oak = way(3, line(600, 800, 600, 1300), nodeBase: 300, highway: "tertiary", oneway: true, name: "Oak Avenue")
        elm[elm.count - 1].endNode = oak[0].startNode
        // A decoy parallel road 40 m east of Main St.
        let decoy = way(9, line(40, 0, 40, 800), nodeBase: 900, highway: "service", name: "Alley")
        main += []
        return InMemoryRoadSource(main + elm + oak + decoy)
    }

    func testMatcherFollowsTheRouteNotTheDecoy() {
        let route = cityRoute()
        let m = MapMatcher().match(route.polyline, roads: cityRoads())
        let matched = m.compactMap { $0 }
        XCTAssertGreaterThan(Double(matched.count) / Double(m.count), 0.95)
        XCTAssertFalse(matched.contains { $0.segment.wayId == 9 }, "matched the decoy")
        let onMain = matched.filter { $0.distanceAlong < 780 }
        XCTAssertTrue(onMain.allSatisfy { $0.segment.wayId == 1 && $0.forward })
        let onOak = matched.filter { $0.distanceAlong > 1420 }
        XCTAssertTrue(onOak.allSatisfy { $0.segment.wayId == 3 && $0.forward })
    }

    func testLaneGuidanceForRightTurn() {
        let route = cityRoute()
        let m = MapMatcher().match(route.polyline, roads: cityRoads())
        let g = LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .turnRight)
        XCTAssertEqual(g?.lanes.map(\.recommended), [false, false, true])
        XCTAssertEqual(g?.lanes[2].indications, ["through", "right"])
        let straight = LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .continueStraight)
        XCTAssertEqual(straight?.lanes.map(\.recommended), [false, true, true])
        let left = LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .turnLeft)
        XCTAssertEqual(left?.lanes.map(\.recommended), [true, false, false])
    }

    func testNoLaneDataMeansNoGuidance() {
        let route = cityRoute()
        let m = MapMatcher().match(route.polyline, roads: cityRoads(mainLanes: nil))
        XCTAssertNil(LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .turnRight))
        // Data that doesn't allow the maneuver: stay silent rather than guess.
        let m2 = MapMatcher().match(route.polyline, roads: cityRoads(mainLanes: "through|through"))
        XCTAssertNil(LaneAdvisor.guidance(matches: m2, maneuverDistance: 800, kind: .turnRight))
        // Kinds we never advise on.
        XCTAssertNil(LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .merge))
    }

    func testLaneParsing() {
        XCTAssertEqual(LaneAdvisor.parse("left|through|through;right"), [["left"], ["through"], ["through", "right"]])
        XCTAssertEqual(LaneAdvisor.parse("left||right"), [["left"], ["none"], ["right"]])
    }

    func testChainedLaneNarrowing() {
        // Two right lanes; next maneuver soon after is a left -> prefer the leftmost of them.
        let roads = cityRoads(mainLanes: "left|right|right")
        let m = MapMatcher().match(cityRoute().polyline, roads: roads)
        let g = LaneAdvisor.guidance(matches: m, maneuverDistance: 800, kind: .turnRight, nextKind: .turnLeft, nextDistance: 950)
        XCTAssertEqual(g?.lanes.map(\.recommended), [false, true, false])
    }

    func testSpeedLimitByDirection() {
        let roads = cityRoads()
        let r = SpeedLimitResolver()
        let north = r.limit(at: LocationFix(coordinate: Frame.p(2, 300), course: 0, timestamp: 0), roads: roads)
        XCTAssertEqual(north, SpeedLimitResult(mph: 30, source: .posted, segmentId: north!.segmentId))
        let south = r.limit(at: LocationFix(coordinate: Frame.p(2, 300), course: 180, timestamp: 0), roads: roads)
        XCTAssertEqual(south?.mph, 35)
        // Elm has no posted limit -> estimate for residential, labeled as such.
        let elm = r.limit(at: LocationFix(coordinate: Frame.p(300, 801), course: 90, timestamp: 0), roads: roads)
        XCTAssertEqual(elm?.source, .estimated); XCTAssertEqual(elm?.mph, 25)
        // Wrong way on a oneway with a heading: no match from Oak.
        let wrongWay = r.limit(at: LocationFix(coordinate: Frame.p(600, 1000), course: 180, timestamp: 0), roads: roads)
        XCTAssertNil(wrongWay)
    }

    func testMaxspeedParsing() {
        XCTAssertEqual(SpeedLimitResolver.parseMaxspeedMph("35 mph"), 35)
        XCTAssertEqual(SpeedLimitResolver.parseMaxspeedMph("50")!, 31.07, accuracy: 0.01)
        XCTAssertNil(SpeedLimitResolver.parseMaxspeedMph("signals"))
    }

    func testPolylineCodecRoundTrip() {
        let pts = line(0, 0, 500, 500, every: 50)
        let back = PolylineCodec.decode(PolylineCodec.encode(pts))
        XCTAssertEqual(back.count, pts.count)
        for (a, b) in zip(pts, back) { XCTAssertLessThan(Geo.distance(a, b), 1.5) }
        XCTAssertEqual(PolylineCodec.encode([Coordinate(lat: 38.5, lon: -120.2), Coordinate(lat: 40.7, lon: -120.95), Coordinate(lat: 43.252, lon: -126.453)]),
                       "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
    }
}
