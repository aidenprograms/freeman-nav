import XCTest
@testable import NavCore

final class TollAdviceTests: XCTestCase {
    func r(_ min: Double, _ tolls: Bool) -> RouteSummary { RouteSummary(seconds: min * 60, hasTolls: tolls) }

    func testFastestWithoutTollsNeedsNoChoice() {
        XCTAssertEqual(TollAdvice.compare(fastest: [r(20, false), r(25, true)], avoiding: [r(20, false)]), .fastestHasNoTolls)
    }

    func testTimeDifferenceIsRoundedMinutes() {
        let a = TollAdvice.compare(fastest: [r(20, true)], avoiding: [r(26.4, false), r(30, false)])
        XCTAssertEqual(a, .tollFreeCosts(minutes: 6))
        XCTAssertEqual(a.message(avoiding: false), "Avoiding tolls adds 6 min.")
        XCTAssertEqual(a.message(avoiding: true), "No tolls, 6 min slower than the fastest route.")
        XCTAssertFalse(a.isWarning(avoiding: true))
    }

    func testTollFreeAlternateFromTheNormalRequestCounts() {
        XCTAssertEqual(TollAdvice.compare(fastest: [r(20, true), r(22, false)], avoiding: []), .tollFreeCosts(minutes: 2))
    }

    func testAboutTheSame() {
        let a = TollAdvice.compare(fastest: [r(20, true)], avoiding: [r(20.2, false)])
        XCTAssertEqual(a, .tollFreeCosts(minutes: 0))
        XCTAssertEqual(a.message(avoiding: false), "A toll-free route takes about the same time.")
    }

    func testNoTollFreeRouteWarnsOnlyWhenAvoiding() {
        let a = TollAdvice.compare(fastest: [r(20, true)], avoiding: [r(21, true)])
        XCTAssertEqual(a, .noTollFreeRoute)
        XCTAssertTrue(a.isWarning(avoiding: true))
        XCTAssertFalse(a.isWarning(avoiding: false))
        XCTAssertEqual(a.message(avoiding: true), "No toll-free route found. This route has tolls.")
    }

    func testFailedRequestsGiveNoClaim() {
        XCTAssertEqual(TollAdvice.compare(fastest: nil, avoiding: [r(20, false)]), .unknown)
        XCTAssertEqual(TollAdvice.compare(fastest: [r(20, true)], avoiding: nil), .unknown)
        XCTAssertNil(TollAdvice.unknown.message(avoiding: true))
    }

    func testRoutesToShow() {
        let fastest = [r(20, true), r(23, false)]
        let avoiding = [r(25, false), r(23, false)]
        // Not avoiding: the normal list unchanged.
        XCTAssertEqual(TollAdvice.routesToShow(avoidTolls: false, fastest: fastest, avoiding: avoiding).map(\.index), [0, 1])
        // Avoiding: toll-free only, fastest first, no duplicate of the 23-minute route.
        let shown = TollAdvice.routesToShow(avoidTolls: true, fastest: fastest, avoiding: avoiding)
        XCTAssertEqual(shown.map { "\($0.fromAvoiding)-\($0.index)" }, ["true-1", "true-0"])
        // Avoiding but nothing is toll-free: show what the avoid request found.
        let none = TollAdvice.routesToShow(avoidTolls: true, fastest: [r(20, true)], avoiding: [r(21, true)])
        XCTAssertEqual(none.map { "\($0.fromAvoiding)-\($0.index)" }, ["true-0"])
    }
}
