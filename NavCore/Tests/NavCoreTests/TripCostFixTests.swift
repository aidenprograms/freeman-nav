import XCTest
@testable import NavCore

/// 1.0.14: the cost line says what's missing, gas after a reroute counts the miles already driven,
/// and lane results from an old route never land on a new one.
final class TripCostFixTests: XCTestCase {

    // MARK: what's missing (fresh install, MPG only, price only, both, city + highway)

    func testMissingSaysWhatToAdd() {
        var v = VehicleCost()
        XCTAssertEqual(v.missing, .mpgAndPrice)
        XCTAssertEqual(v.missing?.hint, "Add your MPG and gas price to see gas cost")
        v.mpg = 30
        XCTAssertEqual(v.missing, .price)
        XCTAssertEqual(v.missing?.hint, "Add your gas price to see gas cost")
        v.mpg = nil; v.pricePerGallon = 3.2
        XCTAssertEqual(v.missing, .mpg)
        XCTAssertEqual(v.missing?.hint, "Add your MPG to see gas cost")
        v.mpg = 30
        XCTAssertNil(v.missing)
        v.mpg = nil; v.mpgCity = 25
        XCTAssertEqual(v.missing, .highwayMPG, "city MPG alone isn't enough")
        v.mpgHighway = 34
        XCTAssertNil(v.missing)
        var e = VehicleCost(); e.kind = .electric
        XCTAssertEqual(e.missing?.hint, "Add miles per kWh and the price per kWh to see charging cost")
        e.milesPerKWh = 3.5
        XCTAssertEqual(e.missing?.hint, "Add the price per kWh to see charging cost")
    }

    func testEveryStateGivesACostLine() {
        // Whatever is set, a driving route always gets words: never a blank line.
        let tolls = TollEstimate(items: [], status: .none, notIncluded: [], stale: [], mapKitDisagrees: false)
        for v in [VehicleCost(), { var x = VehicleCost(); x.mpg = 30; return x }(), { var x = VehicleCost(); x.pricePerGallon = 3; return x }()] {
            let c = TripCost(tolls: tolls, energy: v.cost(meters: 16_093, seconds: 900), energyWord: v.energyWord)
            XCTAssertFalse(c.headline.isEmpty)
            XCTAssertNotNil(v.missing)
        }
    }

    // MARK: gas after a reroute

    func testGasAfterRerouteIsMilesDrivenPlusTheNewRoute() {
        var v = VehicleCost(); v.mpg = 25; v.pricePerGallon = 4
        var odo = TripOdometer()
        odo.reroute(passedAlong: 8_046.72, elapsed: 600)          // 5 miles driven on the first route
        odo.reroute(passedAlong: 3_218.688, elapsed: 900)          // 2 more on the second
        let gas = odo.energy(vehicle: v, routeMeters: 16_093.44, routeSeconds: 900)!   // 10 miles left on the third
        XCTAssertEqual(gas, 17.0 / 25 * 4, accuracy: 0.001)
        XCTAssertEqual(odo.drivenMeters, 11_265.408, accuracy: 0.01)
        XCTAssertNil(odo.energy(vehicle: VehicleCost(), routeMeters: 1000, routeSeconds: 60))
    }

    func testUnfinishedTripCountsOnlyWhatWasDriven() {
        var v = VehicleCost(); v.mpg = 20; v.pricePerGallon = 3
        var odo = TripOdometer()
        odo.reroute(passedAlong: 16_093.44, elapsed: 900)   // 10 miles, then a reroute
        XCTAssertEqual(odo.drivenEnergy(vehicle: v, plusAlong: 16_093.44, seconds: 900)!, 20.0 / 20 * 3, accuracy: 0.001)
    }

    func testEndNearTheDestinationCountsAsFinished() {
        XCTAssertTrue(TripOdometer.finished(arrived: true, remainingMeters: 5_000))
        XCTAssertTrue(TripOdometer.finished(arrived: false, remainingMeters: 250))
        XCTAssertFalse(TripOdometer.finished(arrived: false, remainingMeters: 2_000))
    }

    // MARK: lanes belong to the route they were matched on

    func testLaneResultsFromAnOldRouteAreIgnored() {
        var jobs = RouteJobs()
        let first = jobs.begin()
        let second = jobs.begin()          // a reroute while the first match was still running
        XCTAssertFalse(jobs.isCurrent(first))
        XCTAssertTrue(jobs.isCurrent(second))
        jobs.cancel()                      // End
        XCTAssertFalse(jobs.isCurrent(second))
    }

    func testMatchingTheFirstStretchEqualsTheSameStretchOfTheWholeMatch() {
        // A straight road with a side road; matching 0-300 m alone gives the same answer as the whole match there.
        let a = Frame.p(0, 0), b = Frame.p(0, 400), c = Frame.p(0, 800)
        let roads = InMemoryRoadSource([
            RoadSegment(id: 1, wayId: 10, startNode: 1, endNode: 2, a: a, b: b, highway: "primary"),
            RoadSegment(id: 2, wayId: 10, startNode: 2, endNode: 3, a: b, b: c, highway: "primary"),
        ])
        let line = Polyline([a, c])
        let whole = MapMatcher().match(line, roads: roads)
        let first = MapMatcher().match(line, roads: roads, range: 0...300)
        let rest = MapMatcher().match(line, roads: roads, range: 300...line.length)
        XCTAssertEqual(first.compactMap { $0 }.map(\.segment.id), whole.compactMap { $0 }.filter { $0.distanceAlong <= 300 }.map(\.segment.id))
        XCTAssertEqual(MapMatcher.merge(first, rest).map { $0?.segment.id }, whole.map { $0?.segment.id })
    }
}
