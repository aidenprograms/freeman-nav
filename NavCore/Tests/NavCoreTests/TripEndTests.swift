import XCTest
@testable import NavCore

final class TripEndTests: XCTestCase {
    private let dest = Frame.p(0, 0)
    private let mph = Geo.metersPerMile / 3600

    func testArrivedWhenGuidanceSaidSo() {
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: true, last: Frame.p(5000, 0), destinations: [dest]), .arrived)
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: true, last: nil, destinations: []), .arrived)
    }

    func testArrivedWithin75Meters() {
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: false, last: Frame.p(74, 0), destinations: [dest]), .arrived)
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: false, last: Frame.p(0, -76), destinations: [dest]), .ended)
    }

    /// A big place's map pin can be far from where its route stops; either one counts.
    func testEitherPinOrEndOfRouteCounts() {
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: false, last: Frame.p(300, 0), destinations: [dest, Frame.p(320, 0)]), .arrived)
    }

    func testEndedWithoutALocation() {
        XCTAssertEqual(TripEnd.outcome(guidanceArrived: false, last: nil, destinations: [dest]), .ended)
    }

    func testAtWhenSlowOrUnknownSpeedNearWhenMoving() {
        XCTAssertEqual(TripEnd.label(place: "Joe's Diner", speed: 0), "at Joe's Diner")
        XCTAssertEqual(TripEnd.label(place: "Joe's Diner", speed: nil), "at Joe's Diner")
        XCTAssertEqual(TripEnd.label(place: "Joe's Diner", speed: 9.9 * mph), "at Joe's Diner")
        XCTAssertEqual(TripEnd.label(place: "Joe's Diner", speed: 10.1 * mph), "near Joe's Diner")
    }

    func testNoLabelWithoutAPlace() {
        XCTAssertNil(TripEnd.label(place: nil, speed: 0))
        XCTAssertNil(TripEnd.label(place: "  ", speed: 20))
    }

    func testClosestNamedPlaceWithin50Meters() {
        let here = Frame.p(0, 0)
        let places: [(name: String?, coordinate: Coordinate)] = [
            ("Library", Frame.p(40, 0)), ("Cafe", Frame.p(0, 20)), (nil, Frame.p(5, 0)), (" ", Frame.p(6, 0)), ("School", Frame.p(51, 0)),
        ]
        XCTAssertEqual(TripEnd.closestPlace(places, to: here), "Cafe")
        XCTAssertNil(TripEnd.closestPlace([("School", Frame.p(51, 0))], to: here))
        XCTAssertNil(TripEnd.closestPlace([], to: here))
    }

    func testShortAddress() {
        XCTAssertEqual(TripEnd.shortAddress(street: "12 Main Street", city: "Boston"), "12 Main Street, Boston")
        XCTAssertEqual(TripEnd.shortAddress(street: "12 Main Street, Boston", city: "Boston"), "12 Main Street, Boston")
        XCTAssertEqual(TripEnd.shortAddress(street: "12 Main Street, Boston, MA", city: "Boston"), "12 Main Street, Boston, MA")
        XCTAssertEqual(TripEnd.shortAddress(street: "12 Boston Street", city: "Boston"), "12 Boston Street, Boston")
        XCTAssertEqual(TripEnd.shortAddress(street: "12 Main Street", city: nil), "12 Main Street")
        XCTAssertNil(TripEnd.shortAddress(street: nil, city: "Boston"))
        XCTAssertNil(TripEnd.shortAddress(street: " ", city: "Boston"))
    }
}
