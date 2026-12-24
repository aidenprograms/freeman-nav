import Foundation
import XCTest
@testable import NavCore

/// Automatic gas price: EIA weekly averages (city, then state, then region adjusted for state tax), the driver's own
/// fill-ups nearby, and the price typed by hand. Small hand-made files for the rules; the real published file and
/// state outlines for the six towns.
final class GasPriceTests: XCTestCase {

    // MARK: fixtures

    static func file(week: String = "2026-12-21", mutate: (inout [String: Any]) -> Void = { _ in }) -> Data {
        func p(_ v: Double, _ w: String = week) -> [String: Any] { ["price": v, "week": w] }
        var d: [String: Any] = [
            "format": 1, "week": week, "built": "\(week)T12:00:00Z",
            "sources": ["gasoline": "https://www.eia.gov/petroleum/gasdiesel/xls/pswrgvwall.xls",
                        "diesel": "https://www.eia.gov/petroleum/gasdiesel/xls/psw18vwall.xls", "note": "EIA"],
            "areas": [
                ["id": "city:boston", "kind": "city", "name": "Boston", "state": "MA", "lat": 42.3601, "lon": -71.0589, "radiusKm": 40,
                 "prices": ["regular": p(3.301), "midgrade": p(3.932), "premium": p(4.307)]],
                ["id": "city:chicago", "kind": "city", "name": "Chicago", "state": "IL", "lat": 41.8781, "lon": -87.6298, "radiusKm": 40,
                 "prices": ["regular": p(3.686), "midgrade": p(4.36), "premium": p(4.93)]],
                ["id": "state:MA", "kind": "state", "name": "Massachusetts", "state": "MA",
                 "prices": ["regular": p(3.269), "midgrade": p(3.925)]],   // no premium: falls through to the region
                ["id": "state:CA", "kind": "state", "name": "California", "state": "CA",
                 "prices": ["regular": p(4.988), "diesel": p(6.293)]],
                ["id": "region:1A", "kind": "region", "name": "New England", "states": ["CT", "ME", "MA", "NH", "RI", "VT"],
                 "prices": ["regular": p(3.326), "midgrade": p(4.014), "premium": p(4.371), "diesel": p(5.404)]],
                ["id": "region:2", "kind": "region", "name": "Midwest",
                 "states": ["IL", "IN", "IA", "KS", "KY", "MI", "MN", "MO", "NE", "ND", "SD", "OH", "OK", "TN", "WI"],
                 "prices": ["regular": p(3.028), "midgrade": p(3.534), "premium": p(4.139), "diesel": p(4.603)]],
                ["id": "region:5", "kind": "region", "name": "West Coast", "states": ["AK", "AZ", "CA", "HI", "NV", "OR", "WA"],
                 "prices": ["regular": p(4.439)]],
                ["id": "region:5xCA", "kind": "region", "name": "West Coast except California", "states": ["AK", "AZ", "HI", "NV", "OR", "WA"],
                 "prices": ["diesel": p(5.15)]],
            ],
            "tax": [
                "asOf": "2026-07-01", "sheet": "July 2026 (revised)", "source": "https://www.eia.gov/petroleum/marketing/monthly/xls/fueltaxes.xlsx",
                "weightsYear": "2024",
                "state": ["gasoline": ["MA": 0.275593, "IL": 0.717, "IN": 0.645, "CA": 0.7364, "WA": 0.60169],
                          "diesel": ["MA": 0.275593, "IL": 0.792, "IN": 0.64, "CA": 0.9294, "WA": 0.63169]],
                "region": ["gasoline": ["1A": 0.27902, "2": 0.40576, "5": 0.57789],
                           "diesel": ["1A": 0.34475, "2": 0.41471, "5xCA": 0.34193]],
                "names": ["MA": "Massachusetts", "IL": "Illinois", "IN": "Indiana", "CA": "California", "WA": "Washington"],
            ],
        ]
        mutate(&d)
        return try! JSONSerialization.data(withJSONObject: d)
    }

    static let prices = try! GasPriceFile.load(file())
    static let now = Date(timeIntervalSince1970: 1_798_070_400)   // 2026-12-24 00:00 UTC

    // Places (public town centres).
    static let cambridge = (42.3736, -71.1097), wellesley = (42.2968, -71.2924), worcester = (42.2626, -71.8023)
    static let chicago = (41.8781, -87.6298), gary = (41.5934, -87.3464)
    static let mountCarmel = (38.4109, -87.7614), princeton = (38.3553, -87.5675), evansville = (37.9716, -87.5711)

    func area(_ state: String, _ p: (Double, Double), _ g: FuelGrade = .regular) -> AreaPrice? {
        Self.prices.areaPrice(state: state, latitude: p.0, longitude: p.1, grade: g)
    }

    // MARK: city, then state, then region

    func testCityFirstWithinRadiusAndSameState() {
        let c = area("MA", Self.cambridge)!
        XCTAssertEqual(c.price, 3.301); XCTAssertEqual(c.kind, .city); XCTAssertNil(c.taxAdjustment)
        XCTAssertEqual(c.label, "Boston average")
        XCTAssertEqual(area("MA", Self.wellesley)?.kind, .city, "Wellesley is about 20 km from Boston")
        XCTAssertEqual(area("IL", Self.chicago)?.price, 3.686)
        // Gary, Indiana is within 40 km of Chicago but in another state: never Chicago's price.
        XCTAssertNotEqual(area("IN", Self.gary)?.kind, .city)
    }

    func testStateWhenNoCity() {
        let w = area("MA", Self.worcester)!
        XCTAssertEqual(w.kind, .state); XCTAssertEqual(w.price, 3.269); XCTAssertNil(w.taxAdjustment)
        XCTAssertEqual(w.label, "Massachusetts average")
    }

    func testEveryGrade() {
        XCTAssertEqual(area("MA", Self.cambridge, .midgrade)?.price, 3.932)
        XCTAssertEqual(area("MA", Self.cambridge, .premium)?.price, 4.307)
        XCTAssertEqual(area("MA", Self.worcester, .midgrade)?.price, 3.925)
        // A grade the state doesn't have (blank) goes on to the region, adjusted for tax.
        let prem = area("MA", Self.worcester, .premium)!
        XCTAssertEqual(prem.kind, .region)
        XCTAssertEqual(prem.price, 4.371 + (0.275593 - 0.27902), accuracy: 0.0001)
    }

    func testRegionAdjustedForStateTaxOnce() {
        let mc = area("IL", Self.mountCarmel)!
        XCTAssertEqual(mc.kind, .region)
        XCTAssertEqual(mc.taxAdjustment!, 0.717 - 0.40576, accuracy: 0.00001)
        XCTAssertEqual(mc.price, 3.028 + 0.717 - 0.40576, accuracy: 0.00001, "region + (state tax − region average tax), never + the whole tax")
        XCTAssertEqual(mc.label, "Midwest average, adjusted for Illinois tax")
        let ev = area("IN", Self.evansville)!
        XCTAssertEqual(ev.price, 3.028 + 0.645 - 0.40576, accuracy: 0.00001)
    }

    func testDieselRegionsAndCalifornia() {
        let ma = area("MA", Self.cambridge, .diesel)!
        XCTAssertEqual(ma.kind, .region, "diesel has no city or Massachusetts price")
        XCTAssertEqual(ma.price, 5.404 + 0.275593 - 0.34475, accuracy: 0.00001)
        let ca = area("CA", (34.05, -118.24), .diesel)!
        XCTAssertEqual(ca.kind, .state); XCTAssertEqual(ca.price, 6.293); XCTAssertNil(ca.taxAdjustment)
        let wa = area("WA", (47.6, -122.3), .diesel)!
        XCTAssertEqual(wa.label, "West Coast except California average, adjusted for Washington tax")
        XCTAssertEqual(wa.price, 5.15 + 0.63169 - 0.34193, accuracy: 0.00001)
    }

    func testMissingTaxFigureMeansNoAdjustmentAndSaysSo() {
        // Iowa isn't in the small tax table above: the plain region price, labelled as such.
        let ia = area("IA", (41.6, -93.6))!
        XCTAssertEqual(ia.price, 3.028); XCTAssertNil(ia.taxAdjustment)
        XCTAssertEqual(ia.label, "Midwest average")
    }

    func testOutsideTheUSHasNoAreaPrice() {
        XCTAssertNil(Self.prices.areaPrice(state: nil, latitude: 45.5, longitude: -73.6, grade: .regular))
    }

    // MARK: loading: blank, bad, old, offline

    func testRefusesBadFiles() {
        XCTAssertThrowsError(try GasPriceFile.load(Data("{".utf8)))
        XCTAssertThrowsError(try GasPriceFile.load(Self.file { d in d["format"] = 2 }))
        XCTAssertThrowsError(try GasPriceFile.load(Self.file { d in
            var a = d["areas"] as! [[String: Any]]
            a[0]["prices"] = ["regular": ["price": 32.9, "week": "2026-12-21"]]
            d["areas"] = a
        }), "an impossible price")
        XCTAssertThrowsError(try GasPriceFile.load(Self.file { d in
            d["areas"] = (d["areas"] as! [[String: Any]]).filter { ($0["kind"] as! String) != "region" }
        }), "no regions at all")
        // Older than the one in use: refused.
        XCTAssertThrowsError(try GasPriceFile.load(Self.file(week: "2026-12-14"), replacing: Self.prices))
    }

    func testOfflineUsesBundledAndSkipsDamagedDownload() {
        let bundled = Self.file(week: "2026-12-14")
        XCTAssertEqual(GasPriceFile.best(bundled: bundled, downloaded: nil)?.week, "2026-12-14")
        XCTAssertEqual(GasPriceFile.best(bundled: bundled, downloaded: Data("garbage".utf8))?.week, "2026-12-14")
        XCTAssertEqual(GasPriceFile.best(bundled: bundled, downloaded: Self.file())?.week, "2026-12-21")
        XCTAssertEqual(GasPriceFile.best(bundled: Self.file(), downloaded: bundled)?.week, "2026-12-21", "never an older download")
    }

    func testDateAndOldPrices() {
        let c = area("MA", Self.cambridge)!
        XCTAssertEqual(c.dateText, "Dec 21")
        XCTAssertFalse(c.isOld(now: Self.now))
        let old = try! GasPriceFile.load(Self.file(week: "2026-11-30"))
        let o = old.areaPrice(state: "MA", latitude: Self.cambridge.0, longitude: Self.cambridge.1, grade: .regular)!
        XCTAssertTrue(o.isOld(now: Self.now), "24 days")
        XCTAssertFalse(o.isOld(now: Self.now.addingTimeInterval(-4 * 86_400)), "20 days")
    }

    // MARK: fill-ups

    func fill(_ price: Double, estimate: Double, daysAgo: Double, at p: (Double, Double) = cambridge) -> FillUp {
        FillUp(date: Self.now.addingTimeInterval(-daysAgo * 86_400), latitude: p.0, longitude: p.1,
               grade: .regular, price: price, estimate: estimate)
    }

    func testFillUpDifferenceNearbyOnly() {
        let f = [fill(3.45, estimate: 3.30, daysAgo: 1)]
        let d = FillUps.difference(f, latitude: Self.wellesley.0, longitude: Self.wellesley.1, now: Self.now)!
        XCTAssertEqual(d.difference, 0.15, accuracy: 0.0001); XCTAssertEqual(d.count, 1)
        XCTAssertNil(FillUps.difference(f, latitude: Self.worcester.0, longitude: Self.worcester.1, now: Self.now), "Worcester is ~35 mi away")
    }

    func testRecentFillUpsCountMoreAndOldOnesFade() {
        let f = [fill(3.50, estimate: 3.30, daysAgo: 0), fill(3.10, estimate: 3.30, daysAgo: 45)]
        let d = FillUps.difference(f, latitude: Self.cambridge.0, longitude: Self.cambridge.1, now: Self.now)!
        // weights 1 and 0.5: (0.2·1 − 0.2·0.5) / 1.5
        XCTAssertEqual(d.difference, (0.2 - 0.1) / 1.5, accuracy: 0.0001)
        XCTAssertNil(FillUps.difference([fill(3.5, estimate: 3.3, daysAgo: 91)], latitude: Self.cambridge.0,
                                        longitude: Self.cambridge.1, now: Self.now), "over 3 months: faded out")
    }

    func testTypos() {
        XCTAssertEqual(FillUps.check(price: 3.35, estimate: 3.30), .ok)
        XCTAssertEqual(FillUps.check(price: 33.9, estimate: 3.30), .impossible(suggestion: 3.39))
        XCTAssertEqual(FillUps.check(price: 339, estimate: 3.30), .impossible(suggestion: 3.39))
        XCTAssertEqual(FillUps.check(price: 0.339, estimate: nil), .impossible(suggestion: 3.39))
        XCTAssertEqual(FillUps.check(price: 2.10, estimate: 3.30), .confirm(percent: -36))
        XCTAssertEqual(FillUps.check(price: 4.40, estimate: 3.30), .confirm(percent: 33))
    }

    // MARK: which price wins

    func testOrderHandFillUpsArea() {
        let base = area("MA", Self.cambridge)!
        var v = VehicleCost(); v.mpg = 30
        XCTAssertTrue(v.usesAreaPrice, "on by default with no typed price")
        var q = GasPriceQuote.resolve(vehicle: v, area: base, fillUps: nil)!
        XCTAssertEqual(q.price, 3.301); XCTAssertEqual(q.text(now: Self.now), "Boston average, Dec 21")

        q = GasPriceQuote.resolve(vehicle: v, area: base, fillUps: (0.12, 2))!
        XCTAssertEqual(q.price, 3.421, accuracy: 0.0001)
        XCTAssertEqual(q.text(now: Self.now), "Boston average +$0.12 from your fill-ups, Dec 21")

        v.pricePerGallon = 3.09
        XCTAssertFalse(v.usesAreaPrice, "a typed price turns the default off")
        q = GasPriceQuote.resolve(vehicle: v, area: base, fillUps: (0.12, 2))!
        XCTAssertEqual(q.price, 3.09); XCTAssertEqual(q.text(now: Self.now), "your price")

        v.useAreaPrice = true
        XCTAssertEqual(GasPriceQuote.resolve(vehicle: v, area: base, fillUps: nil)?.price, 3.301)
        // No area price (outside the US): the typed price is still better than nothing.
        XCTAssertEqual(GasPriceQuote.resolve(vehicle: v, area: nil, fillUps: nil)?.price, 3.09)
    }

    func testOldPriceIsSaid() {
        let old = try! GasPriceFile.load(Self.file(week: "2026-11-30"))
        let a = old.areaPrice(state: "MA", latitude: Self.cambridge.0, longitude: Self.cambridge.1, grade: .regular)
        let q = GasPriceQuote.resolve(vehicle: { var v = VehicleCost(); v.mpg = 30; return v }(), area: a, fillUps: nil)!
        XCTAssertEqual(q.text(now: Self.now), "Boston average, Nov 30 (over 3 weeks old)")
    }

    func testOnlyMPGIsNeeded() {
        let a = area("MA", Self.cambridge)
        var v = VehicleCost()
        var priced = v.priced(GasPriceQuote.resolve(vehicle: v, area: a, fillUps: nil))
        XCTAssertEqual(priced.missing, .mpg)
        XCTAssertEqual(priced.missing?.hint, "Add your MPG to see gas cost")
        v.mpg = 30
        priced = v.priced(GasPriceQuote.resolve(vehicle: v, area: a, fillUps: nil))
        XCTAssertNil(priced.missing)
        XCTAssertEqual(priced.cost(meters: 48_280.32, seconds: 3600)!, 30 / 30 * 3.301, accuracy: 0.0001)
        // Outside the US with nothing typed: the price is still missing.
        XCTAssertEqual(v.priced(GasPriceQuote.resolve(vehicle: v, area: nil, fillUps: nil)).missing, .price)
        // Electric cars aren't touched.
        var e = VehicleCost(); e.kind = .electric; e.milesPerKWh = 3.5
        XCTAssertFalse(e.usesAreaPrice)
        XCTAssertEqual(e.priced(nil).missing, .pricePerKWh)
    }

    // MARK: the real files: six towns

    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testRealStateOutlines() throws {
        let s = try StateLocator(data: Data(contentsOf: Self.repo.appendingPathComponent("gas/dist/us-states.bin")))
        XCTAssertEqual(s.state(latitude: Self.mountCarmel.0, longitude: Self.mountCarmel.1), "IL")
        XCTAssertEqual(s.state(latitude: Self.princeton.0, longitude: Self.princeton.1), "IN")
        XCTAssertEqual(s.state(latitude: Self.evansville.0, longitude: Self.evansville.1), "IN")
        XCTAssertEqual(s.state(latitude: Self.cambridge.0, longitude: Self.cambridge.1), "MA")
        XCTAssertEqual(s.state(latitude: Self.wellesley.0, longitude: Self.wellesley.1), "MA")
        XCTAssertEqual(s.state(latitude: Self.chicago.0, longitude: Self.chicago.1), "IL")
        XCTAssertEqual(s.state(latitude: Self.gary.0, longitude: Self.gary.1), "IN")
        XCTAssertNil(s.state(latitude: 40.0, longitude: -60.0), "Atlantic Ocean")
        XCTAssertNil(s.state(latitude: 45.5017, longitude: -73.5673), "Montreal")
        XCTAssertThrowsError(try StateLocator(data: Data("USST".utf8)), "cut short")
    }

    func testRealPublishedFileLoads() throws {
        let f = try GasPriceFile.load(Data(contentsOf: Self.repo.appendingPathComponent("gas/dist/gas-prices.json")))
        for g in FuelGrade.allCases {
            XCTAssertNotNil(f.areaPrice(state: "IL", latitude: Self.mountCarmel.0, longitude: Self.mountCarmel.1, grade: g), "\(g)")
            XCTAssertNotNil(f.areaPrice(state: "MA", latitude: Self.cambridge.0, longitude: Self.cambridge.1, grade: g), "\(g)")
        }
    }
}
