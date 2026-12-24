import Foundation
import XCTest
@testable import NavCore

/// Phase 7: real trips (OpenStreetMap road geometry from tools/tolls/fetch_trips.py) priced by the toll engine and
/// checked against each agency's own toll calculator or rate table. Amounts are for a 2-axle car, in the order
/// E-ZPass MA / I-PASS / other E-ZPass / no transponder. Checked 2026-12-23.
final class TollTripTests: XCTestCase {
    enum Expect {
        case exact([Double])          // one per payment type
        case atLeast([Double])        // some tolls on the trip have no official price
        case unknown                  // the only tolls have no official price
        case none
    }

    struct Trip {
        var name: String
        var expect: Expect
        var source: String
        var departure = "2026-12-23 12:00"
        var zone = "America/New_York"
        var notIncluded: [String] = []
    }

    static let ma = "MassDOT EZDriveMA toll calculator"
    static let il = "Illinois Tollway 2026 rate table"
    static let trips: [Trip] = [
        // Massachusetts: the calculator's answer for the interchanges each route uses.
        Trip(name: "cambridge-wellesley-pike", expect: .exact([1.00, 1.25, 1.25, 1.55]), source: "\(ma), Allston (131) to Newton Corner (127)"),
        Trip(name: "wellesley-cambridge-pike", expect: .exact([1.00, 1.25, 1.25, 1.55]), source: "\(ma), Newton Corner (127) to Allston (131)"),
        Trip(name: "cambridge-wellesley-local", expect: .none, source: "Commonwealth Avenue and Route 16: no toll roads"),
        Trip(name: "boston-springfield", expect: .exact([4.40, 5.80, 5.80, 8.80]), source: "\(ma), Copley (133) to Springfield I-291 (51)"),
        Trip(name: "springfield-boston", expect: .exact([4.40, 5.80, 5.80, 8.80]), source: "\(ma), Springfield I-291 (51) to Copley (133)"),
        Trip(name: "boston-worcester", expect: .exact([2.90, 4.05, 4.05, 6.15]), source: "\(ma), Copley (133) to Millbury/Worcester (96)"),
        Trip(name: "worcester-boston", expect: .exact([2.90, 4.05, 4.05, 6.15]), source: "\(ma), Millbury/Worcester (96) to Copley (133)"),
        Trip(name: "downtown-logan", expect: .exact([1.50, 1.75, 1.75, 2.05]), source: "\(ma), South Boston (135) to Logan Airport (137), Ted Williams Tunnel"),
        Trip(name: "logan-downtown", expect: .unknown, source: "Sumner Tunnel: MassDOT lists the toll zone (STW) but publishes no current rate table"),
        Trip(name: "tobin-southbound", expect: .unknown, source: "Tobin Bridge: MassDOT lists toll zones TLS/TCS but publishes no current rate table"),
        Trip(name: "tobin-northbound", expect: .unknown, source: "Tobin Bridge: MassDOT lists toll zones TLN/TCN but publishes no current rate table"),
        Trip(name: "pike-crossing-128", expect: .none, source: "I-95/Route 128 crosses the Pike at Weston without using it"),
        // Illinois and Indiana.
        Trip(name: "mtcarmel-evansville", expect: .none, source: "IL-1, SR-64, US-41: no toll roads or toll bridges", zone: "America/Chicago"),
        Trip(name: "mtcarmel-chicago", expect: .none, source: "I-57 and the Dan Ryan (I-94) are free; the route uses no Tollway road", zone: "America/Chicago"),
        Trip(name: "chicago-rockford", expect: .exact([4.50, 4.50, 4.50, 9.00]), source: "\(il): Devon Avenue, Elgin, Marengo, Belvidere", zone: "America/Chicago"),
        Trip(name: "rockford-chicago", expect: .exact([4.50, 4.50, 4.50, 9.00]), source: "\(il): Belvidere, Marengo, Elgin, River Road", zone: "America/Chicago"),
        Trip(name: "chicago-rockford", expect: .exact([4.50, 4.50, 4.50, 9.00]), source: "\(il), 2026-12-31 (old prices)",
             departure: "2026-12-31 12:00", zone: "America/Chicago"),
        Trip(name: "chicago-rockford", expect: .exact([7.20, 7.20, 7.20, 10.80]), source: "Illinois Tollway 2027 rate table, 2027-01-01 (new prices)",
             departure: "2027-01-01 12:00", zone: "America/Chicago"),
        Trip(name: "ohare-naperville", expect: .exact([2.15, 2.15, 2.15, 4.30]), source: "\(il): Irving Park Road, York, 63rd Street ramp", zone: "America/Chicago"),
        Trip(name: "naperville-ohare", expect: .exact([2.15, 2.15, 2.15, 4.30]), source: "\(il): 63rd Street ramp, Meyers Road, O'Hare East ramp", zone: "America/Chicago"),
        Trip(name: "chicago-indiana-skyway", expect: .exact([8.10, 8.10, 8.10, 8.10]), source: "Chicago Skyway toll information (2-axle)", zone: "America/Chicago"),
        Trip(name: "indiana-chicago-skyway", expect: .exact([8.10, 8.10, 8.10, 8.10]), source: "Chicago Skyway toll information (2-axle)", zone: "America/Chicago"),
        Trip(name: "stfrancisville-cannonball", expect: .unknown, source: "Wabash Cannonball Bridge: no official rate page found", zone: "America/Chicago"),
        // New York, New England.
        Trip(name: "boston-nyc", expect: .atLeast([15.43, 16.68, 16.68, 19.08]),
             source: "\(ma) Copley to Sturbridge (3.40/4.65/7.05) + MTA RFK Bridge (12.03, non-NY tags pay Tolls by Mail); Thruway New Rochelle unknown",
             notIncluded: ["Manhattan congestion zone"]),
        Trip(name: "nyc-boston", expect: .atLeast([3.40, 4.65, 4.65, 7.05]),
             source: "\(ma) Sturbridge to Copley; Thruway New Rochelle unknown", notIncluded: ["Manhattan congestion zone"]),
        Trip(name: "gwb-into-nyc", expect: .exact([16.79, 16.79, 16.79, 23.30]), source: "Port Authority tolls: E-ZPass peak (non-NY/NJ tags), Tolls by Mail"),
        Trip(name: "gwb-out-of-nyc", expect: .none, source: "Port Authority: no toll leaving New York"),
        Trip(name: "brooklyn-statenisland", expect: .exact([12.03, 12.03, 12.03, 12.03]), source: "MTA Verrazzano-Narrows, westbound (Tolls by Mail price for non-NY tags)"),
        Trip(name: "statenisland-brooklyn", expect: .none, source: "MTA Verrazzano-Narrows charges westbound only"),
        Trip(name: "boston-portland", expect: .atLeast([5.00, 5.00, 5.00, 5.00]),
             source: "Maine Turnpike chart, York to Exit 44, cash (E-ZPass discount is for Maine accounts); Tobin and NH Hampton unknown"),
        Trip(name: "portland-boston", expect: .atLeast([5.00, 5.00, 5.00, 5.00]), source: "Maine Turnpike chart, Exit 44 to York, cash; NH Hampton and Tobin unknown"),
        Trip(name: "boston-manchester-nh", expect: .none, source: "I-93 has no toll south of Hooksett"),
        Trip(name: "boston-concord-nh", expect: .unknown, source: "NH Hooksett toll: NH DOT rate page refuses automated reads, price unknown"),
    ]

    struct Fixture: Decodable { var seconds: Double; var points: [[Double]] }

    func fixture(_ name: String) throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/tolls/\(name).json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func date(_ s: String, _ tz: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: tz)
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func estimate(_ t: Trip, _ pay: TollPayment, departure: String? = nil) throws -> TollEstimate {
        let f = try fixture(t.name)
        let hasTolls: Bool
        if case .none = t.expect { hasTolls = false } else { hasTolls = true }
        return TollEstimator(data: TollTests.data).estimate(
            route: Polyline(f.points.map { Coordinate(lat: $0[0], lon: $0[1]) }), departure: date(departure ?? t.departure, t.zone),
            duration: f.seconds, payment: pay, mapKitHasTolls: hasTolls, now: date("2026-12-23 12:00", "America/New_York"))
    }

    func testAtLeastThirtyTripsMatchTheAgencies() throws {
        XCTAssertGreaterThanOrEqual(Self.trips.count, 30)
        for t in Self.trips {
            for (i, pay) in TollPayment.allCases.enumerated() {
                let e = try estimate(t, pay)
                let label = "\(t.name) \(t.departure) \(pay.rawValue) [\(t.source)]"
                switch t.expect {
                case .exact(let v): XCTAssertEqual(e.status, .exact(v[i]), label)
                case .atLeast(let v): XCTAssertEqual(e.status, .atLeast(v[i]), label)
                case .unknown: XCTAssertEqual(e.status, .unknown, label)
                case .none: XCTAssertEqual(e.status, .none, label)
                }
                XCTAssertEqual(e.notIncluded, t.notIncluded, label)
            }
        }
    }

    func testIllinoisTripAcrossNewYearsMidnight() throws {
        // Leaves the Loop at 11:20 PM on Dec 31: Devon Avenue is passed in 2026, Belvidere in 2027.
        let t = Self.trips.first { $0.name == "chicago-rockford" }!
        let e = try estimate(t, .ipass, departure: "2026-12-31 23:20")
        XCTAssertEqual(e.items.first?.price, 0.75)
        XCTAssertEqual(e.items.last?.price, 2.40)
        let total = try XCTUnwrap(e.amount)
        XCTAssertGreaterThan(total, 4.50)
        XCTAssertLessThan(total, 7.20)
    }

    /// Every flat toll in the file, to the cent, for each payment type: the Mass Pike gantries as the EZDriveMA
    /// calculator prices them (E-ZPass MA / other E-ZPass / pay by plate).
    func testMassPikeGantriesToTheCent() {
        let official: [String: [Double]] = [
            "10": [0.25, 0.30, 0.60], "26": [1.00, 1.15, 1.45], "40": [0.30, 0.35, 0.65], "57": [0.45, 0.50, 0.80],
            "69": [0.55, 0.65, 0.95], "83": [0.50, 0.60, 0.90], "104": [0.45, 0.50, 0.80], "109": [0.25, 0.30, 0.60],
            "113": [0.25, 0.30, 0.60], "120": [0.25, 0.30, 0.60], "126": [0.35, 0.70, 1.00], "130": [1.00, 1.25, 1.55],
            "131": [0.35, 0.70, 1.00],
        ]
        for (mile, v) in official {
            let r = TollTests.data.prices["massdot.pike.\(mile)"]?.first?.rates
            XCTAssertEqual(r?.ezpassMA, v[0], mile); XCTAssertEqual(r?.ezpassOther, v[1], mile)
            XCTAssertEqual(r?.ipass, v[1], mile); XCTAssertEqual(r?.none, v[2], mile)
        }
    }
}
