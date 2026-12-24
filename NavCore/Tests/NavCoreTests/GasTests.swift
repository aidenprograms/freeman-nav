import Foundation
import XCTest
@testable import NavCore

/// 1.0.13 Gas: the fuel estimate, when to search and when to say something, and the words.
final class GasTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_070_400)   // 2026-12-24
    let here = Coordinate(lat: 42.37, lon: -71.12)

    func station(_ id: String, _ price: Double?, hoursOld: Double = 2, detour: Double = 3, miles: Double = 1,
                 open: Bool = true, members: Bool = false) -> GasStation {
        GasStation(id: id, name: "Station \(id)", coordinate: here, price: price,
                   priceUpdated: price == nil ? nil : now.addingTimeInterval(-hoursOld * 3600),
                   detourMinutes: detour, detourMiles: miles, isOpen: open, membersOnly: members)
    }

    // MARK: fuel estimate

    func testFuelLevelFollowsMilesDriven() {
        var f = FuelLevel()
        XCTAssertFalse(f.isSetUp)
        XCTAssertNil(f.rangeMiles(mpg: 30))
        f.tankGallons = 12
        f.filledUp(now: now)
        XCTAssertEqual(f.rangeMiles(mpg: 30)!, 360, accuracy: 0.01)
        f.drove(miles: 90)
        XCTAssertEqual(f.fraction(mpg: 30)!, 0.75, accuracy: 0.001)
        f.setLevel(0.5, now: now)
        XCTAssertEqual(f.gallons(mpg: 30)!, 6, accuracy: 0.001)
        f.drove(miles: 5_000)   // impossible jump ignored
        XCTAssertEqual(f.gallons(mpg: 30)!, 6, accuracy: 0.001)
        f.drove(miles: 400)
        XCTAssertEqual(f.gallons(mpg: 30)!, 0, accuracy: 0.001)   // never below empty
    }

    func testAsksToConfirmAfterTwoWeeksOr300Miles() {
        var f = FuelLevel(); f.tankGallons = 12; f.filledUp(now: now)
        XCTAssertFalse(f.needsConfirm(now: now.addingTimeInterval(13 * 86_400)))
        XCTAssertTrue(f.needsConfirm(now: now.addingTimeInterval(14 * 86_400)))
        f.filledUp(now: now); f.drove(miles: 299)
        XCTAssertFalse(f.needsConfirm(now: now))
        f.drove(miles: 1)
        XCTAssertTrue(f.needsConfirm(now: now))
        XCTAssertFalse(FuelLevel().needsConfirm(now: now))
    }

    func testBands() {
        XCTAssertEqual(GasAdvisor.band(fraction: nil, range: nil), .notSetUp)
        XCTAssertEqual(GasAdvisor.band(fraction: 0.8, range: 300), .high)
        XCTAssertEqual(GasAdvisor.band(fraction: 0.4, range: 150), .middle)
        XCTAssertEqual(GasAdvisor.band(fraction: 0.2, range: 80), .low)
        XCTAssertEqual(GasAdvisor.band(fraction: 0.4, range: 55), .low)        // under 60 miles counts as low
        XCTAssertEqual(GasAdvisor.band(fraction: 0.1, range: 25), .critical)
    }

    // MARK: when to search

    func testNotSetUpNeverSearchesOrWarns() {
        var a = GasAdvisor()
        XCTAssertEqual(a.shouldSearch(fraction: nil, range: nil, remainingMiles: 500, longestGapAhead: 400, atStart: true), .nothing)
        XCTAssertNil(a.ping(stations: [station("a", 3)], fraction: nil, range: nil, gallonsToFill: 0, mpg: 30, now: now,
                            includeMembers: false, atStart: true))
    }

    func testOverHalfChecksOnlyIfArrivingUnder40Miles() {
        var a = GasAdvisor()
        XCTAssertEqual(a.shouldSearch(fraction: 0.8, range: 300, remainingMiles: 100, atStart: true), .nothing)
        XCTAssertEqual(a.shouldSearch(fraction: 0.8, range: 300, remainingMiles: 270, atStart: true), .search)
        let p = a.ping(stations: [station("a", 3.10)], fraction: 0.8, range: 300, gallonsToFill: 3, mpg: 30, now: now,
                       includeMembers: false, atStart: true)
        XCTAssertEqual(p?.kind, .beforeLeaving)
        var b = GasAdvisor()   // mid-trip, not at the start: no check
        XCTAssertEqual(b.shouldSearch(fraction: 0.8, range: 300, remainingMiles: 270, atStart: false), .nothing)
    }

    func testQuarterToHalfChecksOncePerTrip() {
        var a = GasAdvisor()
        XCTAssertEqual(a.shouldSearch(fraction: 0.4, range: 150, remainingMiles: 50, atStart: true), .search)
        XCTAssertEqual(a.shouldSearch(fraction: 0.38, range: 145, remainingMiles: 45, atStart: false), .nothing)
    }

    func testGreatDealPings() {
        var a = GasAdvisor()
        // Median $3.40; $3.05 is 35 cents below; 8 gallons → $2.80 ... too little. 15 gallons: 5.25 - detour.
        let found = [station("a", 3.40), station("b", 3.45), station("c", 3.35), station("deal", 3.05, miles: 1)]
        let p = a.ping(stations: found, fraction: 0.4, range: 150, gallonsToFill: 15, mpg: 30, now: now, includeMembers: false, atStart: false)
        XCTAssertEqual(p?.kind, .greatDeal)
        XCTAssertEqual(p?.station.id, "deal")
        XCTAssertTrue(p!.text.contains("Cheapest of 4 stations found."))
        XCTAssertFalse(p!.text.lowercased().contains("within"))
    }

    func testDealJustUnderTheLimitStaysQuiet() {
        // 24 cents below the median: not a great deal.
        var a = GasAdvisor()
        let found = [station("a", 3.40), station("b", 3.44), station("c", 3.36), station("x", 3.16)]
        XCTAssertNil(a.ping(stations: found, fraction: 0.4, range: 150, gallonsToFill: 30, mpg: 30, now: now, includeMembers: false, atStart: false))
        // 25+ cents below but only $3.90 net after the detour: quiet.
        var b = GasAdvisor()
        let small = [station("a", 3.40), station("b", 3.40), station("c", 3.40), station("y", 3.12, miles: 1)]
        // 14.4 gal × 0.28 = 4.03, detour gas 1/30 × 3.12 = 0.10 → 3.93
        XCTAssertNil(b.ping(stations: small, fraction: 0.4, range: 150, gallonsToFill: 14.4, mpg: 30, now: now, includeMembers: false, atStart: false))
    }

    func testStalePricesNeverMakeADealButShowTheirAge() {
        var a = GasAdvisor()
        let found = [station("a", 3.40), station("b", 3.45), station("c", 3.35), station("old", 2.50, hoursOld: 49)]
        XCTAssertNil(a.ping(stations: found, fraction: 0.4, range: 150, gallonsToFill: 15, mpg: 30, now: now, includeMembers: false, atStart: false))
        XCTAssertEqual(GasAdvisor.age(station("old", 2.5, hoursOld: 49), now: now), "updated 2 days ago")
        XCTAssertEqual(GasAdvisor.age(station("n", nil), now: now), "no price")
    }

    func testLowSuggestsTheBestStop() {
        var a = GasAdvisor()
        XCTAssertEqual(a.shouldSearch(fraction: 0.2, range: 70, remainingMiles: 40, atStart: false), .search)
        let found = [station("far", 3.00, detour: 12), station("ok", 3.20, detour: 2), station("pricey", 3.60, detour: 1)]
        let p = a.ping(stations: found, fraction: 0.2, range: 70, gallonsToFill: 10, mpg: 30, now: now, includeMembers: false, atStart: false)
        XCTAssertEqual(p?.kind, .bestStop)
        XCTAssertEqual(p?.station.id, "ok")   // the 12-minute detour is skipped
    }

    func testUnder30MilesSuggestsTheNearestOpenStationIgnoringPrice() {
        var a = GasAdvisor()
        let found = [station("cheap", 2.90, detour: 6), station("closed", 3.50, detour: 1, open: false), station("near", 3.90, detour: 2)]
        let p = a.ping(stations: found, fraction: 0.08, range: 25, gallonsToFill: 11, mpg: 30, now: now, includeMembers: false, atStart: false)
        XCTAssertEqual(p?.kind, .nearest)
        XCTAssertEqual(p?.station.id, "near")
    }

    func testNoPricesStillGivesTheNearestWhenCritical() {
        var a = GasAdvisor()
        let p = a.ping(stations: [station("a", nil, detour: 4), station("b", nil, detour: 2)], fraction: 0.05, range: 20,
                       gallonsToFill: 11, mpg: 30, now: now, includeMembers: false, atStart: false)
        XCTAssertEqual(p?.station.id, "b")
        var m = GasAdvisor()   // no prices in the middle band: nothing to say
        XCTAssertNil(m.ping(stations: [station("a", nil)], fraction: 0.4, range: 150, gallonsToFill: 6, mpg: 30, now: now,
                            includeMembers: false, atStart: false))
    }

    func testOnePingPerTripPlusOneUnder30() {
        var a = GasAdvisor()
        let found = [station("a", 3.2), station("b", 3.3)]
        XCTAssertNotNil(a.ping(stations: found, fraction: 0.2, range: 70, gallonsToFill: 10, mpg: 30, now: now, includeMembers: false, atStart: false))
        XCTAssertNil(a.ping(stations: found, fraction: 0.18, range: 65, gallonsToFill: 10, mpg: 30, now: now, includeMembers: false, atStart: false))
        XCTAssertNotNil(a.ping(stations: found, fraction: 0.08, range: 28, gallonsToFill: 11, mpg: 30, now: now, includeMembers: false, atStart: false))
        XCTAssertNil(a.ping(stations: found, fraction: 0.05, range: 20, gallonsToFill: 11, mpg: 30, now: now, includeMembers: false, atStart: false))
    }

    func testNotNowKeepsTheTripQuiet() {
        var a = GasAdvisor()
        a.notNow()
        XCTAssertEqual(a.shouldSearch(fraction: 0.2, range: 70, remainingMiles: 40, atStart: false), .nothing)
        XCTAssertNil(a.ping(stations: [station("a", 3)], fraction: 0.2, range: 70, gallonsToFill: 10, mpg: 30, now: now,
                            includeMembers: false, atStart: false))
    }

    func testAtMostThreeSearchesPerTrip() {
        var a = GasAdvisor()
        var n = 0
        for _ in 0..<10 where a.shouldSearch(fraction: 0.1, range: 40, remainingMiles: 30, longestGapAhead: 60, atStart: false) == .search { n += 1 }
        XCTAssertEqual(n, 3)
    }

    func testLongEmptyStretchChecksEarly() {
        var a = GasAdvisor()
        // Over half a tank, but 200 empty miles ahead with 210 miles of range.
        XCTAssertEqual(a.shouldSearch(fraction: 0.6, range: 210, remainingMiles: 250, longestGapAhead: 200, atStart: false), .search)
        var b = GasAdvisor()
        XCTAssertEqual(b.shouldSearch(fraction: 0.6, range: 210, remainingMiles: 250, longestGapAhead: 60, atStart: false), .nothing)
    }

    func testMembersOnlyStationsAreHiddenUnlessAllowed() {
        let list = [station("club", 2.80, members: true), station("a", 3.20)]
        XCTAssertEqual(GasAdvisor.ranked(list, by: .cheapest, gallons: 10, mpg: 30, now: now, includeMembers: false).map(\.id), ["a"])
        XCTAssertEqual(GasAdvisor.ranked(list, by: .cheapest, gallons: 10, mpg: 30, now: now, includeMembers: true).first?.id, "club")
    }

    func testNetSavings() {
        let s = station("a", 3.00, miles: 3)
        // 10 gal × $0.40 = $4.00, minus 3 mi / 30 mpg × $3.00 = $0.30, minus tolls 0
        XCTAssertEqual(GasAdvisor.netSavings(s, median: 3.40, gallons: 10, mpg: 30)!, 3.70, accuracy: 0.001)
    }

    func testNeverShowsNearATurnOrOverSpeech() {
        let a = GasAdvisor()
        let calm = StoryGuidanceWindow(nextDirectionIn: 90, nextManeuverIn: 120, nextManeuverComplex: false, upcomingStep: 3, isOffRoute: false)
        XCTAssertTrue(a.canShow(window: calm, speaking: false, storyPlaying: false))
        XCTAssertFalse(a.canShow(window: calm, speaking: true, storyPlaying: false))
        XCTAssertFalse(a.canShow(window: calm, speaking: false, storyPlaying: true))
        let soon = StoryGuidanceWindow(nextDirectionIn: 20, nextManeuverIn: 120, nextManeuverComplex: false, upcomingStep: 3, isOffRoute: false)
        XCTAssertFalse(a.canShow(window: soon, speaking: false, storyPlaying: false))
        let turn = StoryGuidanceWindow(nextDirectionIn: 90, nextManeuverIn: 15, nextManeuverComplex: false, upcomingStep: 3, isOffRoute: false)
        XCTAssertFalse(a.canShow(window: turn, speaking: false, storyPlaying: false))
    }
}
