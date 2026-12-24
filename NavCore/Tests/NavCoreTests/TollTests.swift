import Foundation
import XCTest
@testable import NavCore

/// Trip cost: toll matching and pricing against the published toll file (tolls/dist/tolls.json), gas, and the
/// words on the route card. Synthetic drives pass real toll points from the file; whole real routes are in
/// TollTripTests.
final class TollTests: XCTestCase {
    static let data: TollData = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tolls/dist/tolls.json").standardized
        return try! TollData.load(try! Data(contentsOf: url))
    }()
    var estimator: TollEstimator { TollEstimator(data: Self.data) }

    func point(_ id: String) -> TollPoint { Self.data.points.first { $0.id == id }! }

    /// A straight drive through a point along `bearing` (default: its charged direction).
    func through(_ p: TollPoint, bearing: Double? = nil, offset: Double = 0, half: Double = 600) -> [Coordinate] {
        let b = bearing ?? p.bearing
        let c = offset == 0 ? p.coordinate : Geo.destination(from: p.coordinate, bearing: b + 90, distance: offset)
        return [Geo.destination(from: c, bearing: b + 180, distance: half), c, Geo.destination(from: c, bearing: b, distance: half)]
    }

    func date(_ s: String, _ tz: String = "America/New_York") -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: tz)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func run(_ coords: [Coordinate], _ pay: TollPayment = .ezpassMA, at: Date? = nil, seconds: Double = 120, mapKit: Bool = true) -> TollEstimate {
        estimator.estimate(route: Polyline(coords), departure: at ?? date("2026-12-23 12:00"), duration: seconds,
                           payment: pay, mapKitHasTolls: mapKit, now: date("2026-12-23 12:00"))
    }

    // MARK: matching

    func testPikeGantryEachPaymentToTheCent() {
        let p = point("massdot.pike120.6040835538")   // Weston, eastbound
        XCTAssertEqual(run(through(p), .ezpassMA).status, .exact(0.25))
        XCTAssertEqual(run(through(p), .ezpassOther).status, .exact(0.30))
        XCTAssertEqual(run(through(p), .ipass).status, .exact(0.30))
        XCTAssertEqual(run(through(p), .none).status, .exact(0.60))
    }

    func testCrossingOverThePikeIsNotAToll() {
        let p = point("massdot.pike120.6040835538")
        let over = run(through(p, bearing: p.bearing + 90), mapKit: false)
        XCTAssertEqual(over.status, .none)
        XCTAssertTrue(over.items.isEmpty)
    }

    func testFrontageRoadBesideThePikeIsNotAToll() {
        let p = point("massdot.pike120.6040835538")
        XCTAssertEqual(run(through(p, offset: 40), mapKit: false).status, .none)
    }

    func testWrongDirectionOnAOneWayTollIsFree() {
        // Verrazzano charges westbound only.
        let w = point("mta.verrazzano.10566120938")
        XCTAssertEqual(run(through(w), .ezpassMA).status, .exact(12.03))
        XCTAssertEqual(run(through(w, bearing: w.bearing + 180), mapKit: false).status, .none)
    }

    func testSeveralGantriesAtOnePlaceCountOnce() {
        // York has two northbound nodes a few meters apart.
        let a = point("maine.exit7.10074126632"), b = point("maine.exit7.12771224843")
        let route = through(a) + through(b).suffix(1)
        let e = run(route, mapKit: true)
        XCTAssertEqual(e.items.count, 1)
    }

    func testLoopPassingTheSameTollTwiceCountsTwice() {
        let p = point("massdot.pike120.6040835538")
        let out = through(p, half: 3_000)
        let back = through(p, half: 3_000)
        let e = run(out + [Geo.destination(from: out.last!, bearing: p.bearing + 90, distance: 200)] + back, mapKit: true)
        XCTAssertEqual(e.items.count, 2)
        XCTAssertEqual(e.status, .exact(0.50))
    }

    func testStartingOrEndingOnTheTollRoad() {
        let p = point("massdot.pike120.6040835538")
        // Start 50 m before the gantry, end 50 m after it.
        XCTAssertEqual(run(through(p, half: 50)).status, .exact(0.25))
        // Start just after the gantry: nothing.
        let after = Geo.destination(from: p.coordinate, bearing: p.bearing, distance: 60)
        XCTAssertEqual(run([after, Geo.destination(from: after, bearing: p.bearing, distance: 500)], mapKit: false).status, .none)
    }

    func testRerouteCountsOnlyWhatIsLeft() {
        let p = point("massdot.pike120.6040835538")
        let route = Polyline(through(p, half: 2_000))
        // Remaining route after passing the gantry.
        let rest = Array(route.points.suffix(1))
        let here = Geo.destination(from: p.coordinate, bearing: p.bearing, distance: 300)
        XCTAssertEqual(run([here] + rest, mapKit: false).status, .none)
        // Rerouted onto another toll: counted.
        let q = point("massdot.pike126.6040835536")
        XCTAssertEqual(run(through(q)).status, .exact(0.35))
    }

    // MARK: dates and time zones

    func testIllinoisPricesByTheDateEachPlazaIsPassed() {
        let p = point("illinois.plaza1.29941431")
        XCTAssertEqual(run(through(p), .ipass, at: date("2026-12-31 12:00", "America/Chicago")).status, .exact(0.95))
        XCTAssertEqual(run(through(p), .ipass, at: date("2027-01-01 00:30", "America/Chicago")).status, .exact(1.50))
        XCTAssertEqual(run(through(p), .none, at: date("2026-12-31 12:00", "America/Chicago")).status, .exact(1.90))
        XCTAssertEqual(run(through(p), .none, at: date("2027-01-01 12:00", "America/Chicago")).status, .exact(2.25))
        // 11:55 PM Eastern is still 10:55 PM in Chicago: 2026 price.
        XCTAssertEqual(run(through(p), .ipass, at: date("2026-12-31 23:55", "America/New_York")).status, .exact(0.95))
    }

    func testTripAcrossMidnightUsesEachPlazasOwnTime() {
        // Two plazas 20 km apart; leave 11:50 PM on Dec 31, 40 minutes of driving.
        let a = point("illinois.plaza1.29941431")
        let start = Geo.destination(from: a.coordinate, bearing: a.bearing + 180, distance: 100)
        let mid = Geo.destination(from: a.coordinate, bearing: a.bearing, distance: 20_000)
        let synthetic = TollPoint(id: "test.b", agency: "illinois", group: "illinois.test", name: "Test plaza", road: "", lat: mid.lat, lon: mid.lon,
                                  bearing: a.bearing, tolerance: 45, kind: "gantry", price: a.price, system: nil, code: nil)
        var d = Self.data
        d.points.append(synthetic)
        let e = TollEstimator(data: d).estimate(route: Polyline([start, a.coordinate, mid, Geo.destination(from: mid, bearing: a.bearing, distance: 100)]),
                                                departure: date("2026-12-31 23:50", "America/Chicago"), duration: 40 * 60,
                                                payment: .ipass, mapKitHasTolls: true, now: date("2026-12-31 23:50", "America/Chicago"))
        XCTAssertEqual(e.items.map(\.price), [0.95, 1.50])
        XCTAssertEqual(e.status, .exact(2.45))
    }

    // MARK: unknown prices and MapKit

    func testUnknownPriceSaysSoAndNeverZero() {
        let t = point("massdot.tobin.1098970424")
        let e = run(through(t), mapKit: true)
        XCTAssertEqual(e.status, .unknown)
        XCTAssertEqual(e.label, "Has tolls, price unknown")
        XCTAssertNil(e.amount)
    }

    func testSomePricesMissingShowsAtLeast() {
        let p = point("massdot.pike131.3340157470")
        let t = point("massdot.tobin.1098970424")
        let far = Geo.destination(from: p.coordinate, bearing: p.bearing, distance: 600)
        let e = run(through(p) + [far] + through(t), mapKit: true)
        XCTAssertEqual(e.status, .atLeast(0.35))
        XCTAssertEqual(e.label, "At least $0.35")
    }

    func testMapKitSaysTollsButNoneMatched() {
        let nowhere = [Coordinate(lat: 42.0, lon: -72.0), Coordinate(lat: 42.01, lon: -72.0)]
        let e = run(nowhere, mapKit: true)
        XCTAssertEqual(e.status, .unknown)
        XCTAssertTrue(e.mapKitDisagrees)
    }

    func testMatchedTollsMapKitDidNotReportAreAbout() {
        let p = point("massdot.pike120.6040835538")
        let e = run(through(p), mapKit: false)
        XCTAssertEqual(e.status, .about(0.25))
        XCTAssertTrue(e.mapKitDisagrees)
        XCTAssertEqual(e.label, "About $0.25")
    }

    func testCongestionZoneIsNotIncluded() {
        let z = point("mta.crz.10089242331")
        let e = run(through(z), mapKit: true)
        XCTAssertEqual(e.notIncluded, ["Manhattan congestion zone"])
        XCTAssertFalse(e.isComplete)
    }

    // MARK: agencies with state-specific discounts

    func testNewYorkDiscountsAreForNewYorkTagsOnly() {
        let rfk = point("mta.rfk.13703746579")
        for pay in TollPayment.allCases { XCTAssertEqual(run(through(rfk), pay).status, .exact(12.03), pay.rawValue) }
        let gwb = point("panynj.gwb.14119432859")
        XCTAssertEqual(run(through(gwb), .ezpassMA).status, .exact(16.79))
        XCTAssertEqual(run(through(gwb), .none).status, .exact(23.30))
        // Leaving New York over the GWB is free.
        XCTAssertEqual(run(through(gwb, bearing: gwb.bearing + 180), mapKit: false).status, .none)
    }

    func testMaineEntryAndExit() {
        let york = point("maine.exit7.10074126632")          // northbound through York
        let exit46 = point("maine.exit46.101329586")
        let gap = Geo.destination(from: york.coordinate, bearing: york.bearing, distance: 700)
        let e = run(through(york) + [gap] + through(exit46), .ezpassMA)
        XCTAssertEqual(e.status, .exact(4.00))   // E-ZPass MA pays the cash price in Maine
        XCTAssertEqual(e.items.first?.name, "York toll to Exit 46 toll")
        // Entering somewhere other than York: price unknown.
        let e2 = run(through(exit46), .ezpassMA)
        XCTAssertEqual(e2.status, .unknown)
    }

    // MARK: the file itself

    func testDamagedOrImpossibleFilesAreRejected() throws {
        XCTAssertThrowsError(try TollData.load(Data("{".utf8)))
        var bad = Self.data
        bad.prices["massdot.pike.120"]![0].rates!.ezpassMA = -1
        XCTAssertThrowsError(try bad.validate())
        bad = Self.data
        bad.prices["massdot.pike.120"]![0].rates!.none = 4_000
        XCTAssertThrowsError(try bad.validate())
        bad = Self.data
        bad.agencies.removeAll { $0.id == "skyway" }
        bad.points.removeAll { $0.agency == "skyway" }
        bad.prices = bad.prices.filter { !$0.key.hasPrefix("skyway") }
        XCTAssertNoThrow(try bad.validate())
        XCTAssertThrowsError(try bad.validate(replacing: Self.data)) { e in
            XCTAssertEqual(e as? TollData.Problem, .missingAgency("skyway"))
        }
    }

    func testOldPricesAreFlagged() {
        XCTAssertTrue(Self.data.stale(at: date("2026-12-23 12:00")).isEmpty)
        XCTAssertEqual(Self.data.stale(at: date("2027-07-01 12:00")).count, Self.data.agencies.count)
    }

    func testRangeBeforeAPaymentIsChosen() {
        let p = point("massdot.pike120.6040835538")
        let r = estimator.range(route: Polyline(through(p)), departure: date("2026-12-23 12:00"), duration: 60, mapKitHasTolls: true)
        XCTAssertEqual(r.low.status, .exact(0.25))
        XCTAssertEqual(r.high.status, .exact(0.60))
    }

    // MARK: gas and words

    func testGasCost() {
        var car = VehicleCost()
        XCTAssertNil(car.cost(meters: 160_934.4, seconds: 7200))
        car.mpg = 30; car.pricePerGallon = 3.00
        XCTAssertEqual(car.cost(meters: 160_934.4, seconds: 7200)!, 10.00, accuracy: 0.001)
        car.mpgCity = 20; car.mpgHighway = 40
        // 100 miles at 25 mph average: all city.
        XCTAssertEqual(car.cost(meters: 160_934.4, seconds: 4 * 3600)!, 15.00, accuracy: 0.001)
        // 100 miles at 60 mph average: all highway.
        XCTAssertEqual(car.cost(meters: 160_934.4, seconds: 6000)!, 7.50, accuracy: 0.001)
        var ev = VehicleCost(); ev.kind = .electric; ev.milesPerKWh = 4; ev.pricePerKWh = 0.20
        XCTAssertEqual(ev.cost(meters: 160_934.4, seconds: 7200)!, 5.00, accuracy: 0.001)
    }

    func testGasPriceReminderAfter30Days() {
        var car = VehicleCost(); car.mpg = 30; car.pricePerGallon = 3
        car.priceSet = date("2026-11-01 12:00")
        XCTAssertFalse(car.priceIsOld(now: date("2026-11-30 12:00")))
        XCTAssertTrue(car.priceIsOld(now: date("2026-12-02 12:00")))
    }

    func testHeadlineAndComparison() {
        let tolls = TollEstimate(items: [], status: .exact(3.40), notIncluded: [], stale: [], mapKitDisagrees: false)
        let withGas = TripCost(tolls: tolls, energy: 14.60)
        XCTAssertEqual(withGas.headline, "About $18.00: $3.40 tolls + $14.60 gas")
        XCTAssertEqual(TripCost(tolls: tolls, energy: nil).headline, "$3.40 tolls")
        let noTolls = TollEstimate(items: [], status: .none, notIncluded: [], stale: [], mapKitDisagrees: false)
        XCTAssertEqual(TripCost(tolls: noTolls, energy: 0.21).headline, "About $0.21 gas, no tolls")
        let unknown = TollEstimate(items: [], status: .unknown, notIncluded: [], stale: [], mapKitDisagrees: false)
        XCTAssertEqual(TripCost(tolls: unknown, energy: 14.60).headline, "At least $14.60: tolls price unknown + $14.60 gas")
        let free = TripCost(tolls: TollEstimate(items: [], status: .none, notIncluded: [], stale: [], mapKitDisagrees: false), energy: 15.00)
        XCTAssertEqual(free.compared(to: withGas, seconds: 40 * 60, otherSeconds: 28 * 60), "Saves $3.00, 12 min slower")
        XCTAssertNil(free.compared(to: TripCost(tolls: unknown, energy: 14.6), seconds: 1, otherSeconds: 1))
    }

    func testRerouteKeepsTollsAlreadyPassedAndPricesTheNewRoute() {
        let a = point("massdot.pike120.6040835538"), b = point("massdot.pike126.6040835536")
        let route = through(a) + [Geo.destination(from: a.coordinate, bearing: a.bearing, distance: 3_000)] + through(b)
        let e = run(route)
        XCTAssertEqual(e.status, .exact(0.60))
        let (passed, ahead) = e.split(at: e.items[0].distanceAlong + 100)
        XCTAssertEqual(passed.status, .exact(0.25))
        XCTAssertEqual(ahead.status, .exact(0.35))
        // Rerouted off the Pike after Weston: the new route has no tolls.
        let none = TollEstimate(items: [], status: .none, notIncluded: [], stale: [], mapKitDisagrees: false)
        XCTAssertEqual(TollEstimate.combine([passed, none]).status, .exact(0.25))
        // Rerouted onto a road whose toll price is unknown: at least what's known.
        let unknown = run(through(point("massdot.tobin.1098970424")))
        XCTAssertEqual(TollEstimate.combine([passed, unknown]).status, .atLeast(0.25))
    }

    func testRoundTripPricesEachDirection() {
        let gwb = point("panynj.gwb.14119432859")
        let out = TripCost(tolls: run(through(gwb), .ezpassMA), energy: 5)
        let back = TripCost(tolls: run(through(gwb, bearing: gwb.bearing + 180), .ezpassMA, mapKit: false), energy: 5)
        let both = TripCost.roundTrip(out, back)
        XCTAssertEqual(both.tolls.status, .exact(16.79))
        XCTAssertEqual(both.energy, 10)
    }
}
