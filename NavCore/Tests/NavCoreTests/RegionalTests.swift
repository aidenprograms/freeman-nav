import Foundation
import XCTest
@testable import NavCore

/// Regional agencies (1.0.10): schedules from the weekly static files. Fixtures are the real Rides Mass
/// Transit District files built on 2026-12-22 (index, Roads Church Shelter, Mount Carmel Library).
final class RegionalTests: XCTestCase {
    let chicago = TimeZone(identifier: "America/Chicago")!

    func data(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/regional"))
        return try Data(contentsOf: url)
    }
    func index() throws -> RegionalIndex { try RegionalIndex.decode(data("rides-index")) }
    func events(_ stop: String) throws -> [RegionalStopEvent] { try RegionalStopEvent.decodeFile(data("rides-\(stop)")) }
    func stop(_ idx: RegionalIndex, _ id: String) throws -> RegionalIndex.Stop { try XCTUnwrap(idx.stops.first { $0.stopID == id }) }

    /// Local Chicago time.
    func ct(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = chicago
        return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    func hhmm(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = chicago
        let x = c.dateComponents([.hour, .minute], from: d)
        return String(format: "%d:%02d", x.hour!, x.minute!)
    }

    /// Aiden's check: the Aces route leaves Roads Church Shelter hourly, 7:00 to 16:00, Monday to Friday.
    func testMountCarmelAcesHourlyOnWeekdays() throws {
        let idx = try index(), s = try stop(idx, "201443"), ev = try events("201443")
        let wed = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2026, 12, 23, 6, 30), window: 11 * 3600)
            .filter { $0.route.displayName == "Mount Carmel Aces" }
        XCTAssertEqual(wed.map { hhmm($0.time.scheduled) }, ["7:00", "8:00", "9:00", "10:00", "11:00", "12:00", "13:00", "14:00", "15:00", "16:00"])
        XCTAssertTrue(wed.allSatisfy { $0.time.label(at: ct(2026, 12, 23, 6, 30)) == .scheduled })
        XCTAssertEqual(wed.first?.trip?.serviceDate, "20261223")
        XCTAssertEqual(wed.first?.trip?.feed, .other("rg-rides"))
        XCTAssertEqual(wed.first?.stop.timeZone, "America/Chicago")

        let sat = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2026, 12, 26, 6, 30), window: 11 * 3600)
        XCTAssertTrue(sat.isEmpty)
        let mon = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2027, 1, 4, 6, 30), window: 11 * 3600)
        XCTAssertEqual(mon.count, 10)
    }

    /// The agency removed Christmas Eve and Christmas Day from the weekday service.
    func testHolidaysRemovedByTheAgency() throws {
        let idx = try index(), s = try stop(idx, "201443"), ev = try events("201443")
        for day in [24, 25] {
            XCTAssertTrue(try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2026, 12, day, 6), window: 12 * 3600).isEmpty, "Dec \(day)")
        }
    }

    /// The loop ends where it starts: the 7:58 arrival back at Roads Church is not a departure.
    func testLastStopOfALoopIsNotADeparture() throws {
        let idx = try index(), s = try stop(idx, "201443"), ev = try events("201443")
        let deps = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2026, 12, 23, 7, 30), window: 3600)
        XCTAssertEqual(deps.map { hhmm($0.time.scheduled) }, ["8:00"])
    }

    func testDirectTripBothWaysAroundTheLoop() throws {
        let idx = try index()
        let church = RegionalSchedule.Candidate(stop: try stop(idx, "201443"), events: try events("201443"), walkSeconds: 120, walkMeters: 150)
        let library = RegionalSchedule.Candidate(stop: try stop(idx, "201449"), events: try events("201449"), walkSeconds: 60, walkMeters: 70)
        let place = Coordinate(lat: 38.4040, lon: -87.7710), dest = Coordinate(lat: 38.4100, lon: -87.7600)

        // Church -> Library: board 7:00 (leave 6:58), off at the Library 7:22, arrive 7:23.
        let out = try RegionalSchedule.directTrips(from: [church], to: [library], from: place, to: dest, index: idx,
                                                   time: ct(2026, 12, 23, 6, 50), fetchedAt: ct(2026, 12, 23, 6, 50))
        let first = try XCTUnwrap(out.first)
        XCTAssertEqual(first.legs.map(\.mode), [.walk, .bus, .walk])
        XCTAssertEqual(hhmm(first.departure.scheduled), "6:58")
        XCTAssertEqual(hhmm(first.legs[1].departure.scheduled), "7:00")
        XCTAssertEqual(hhmm(first.legs[1].arrival.scheduled), "7:22")
        XCTAssertEqual(hhmm(first.arrival.scheduled), "7:23")
        XCTAssertEqual(first.legs[1].from.name, "Roads Church Shelter")
        XCTAssertEqual(first.legs[1].to.name, "Mount Carmel Library")
        XCTAssertEqual(out.count, 5)
        XCTAssertEqual(out.map { hhmm($0.legs[1].departure.scheduled) }, ["7:00", "8:00", "9:00", "10:00", "11:00"])

        // Library -> Church: board at the Library 7:22, ride the rest of the loop, off at the Church 7:58.
        let back = try RegionalSchedule.directTrips(from: [library], to: [church], from: dest, to: place, index: idx,
                                                    time: ct(2026, 12, 23, 7, 0), fetchedAt: ct(2026, 12, 23, 7, 0))
        let b = try XCTUnwrap(back.first)
        XCTAssertEqual(hhmm(b.legs[1].departure.scheduled), "7:22")
        XCTAssertEqual(hhmm(b.legs[1].arrival.scheduled), "7:58")

        // None on Saturday.
        XCTAssertTrue(try RegionalSchedule.directTrips(from: [church], to: [library], from: place, to: dest, index: idx,
                                                       time: ct(2026, 12, 26, 6), fetchedAt: Date()).isEmpty)
    }

    func testArriveBy() throws {
        let idx = try index()
        let church = RegionalSchedule.Candidate(stop: try stop(idx, "201443"), events: try events("201443"), walkSeconds: 0, walkMeters: 0)
        let library = RegionalSchedule.Candidate(stop: try stop(idx, "201449"), events: try events("201449"), walkSeconds: 0, walkMeters: 0)
        let out = try RegionalSchedule.directTrips(from: [church], to: [library], from: church.stop.coordinate, to: library.stop.coordinate,
                                                   index: idx, time: ct(2026, 12, 23, 10, 0), arriveBy: true, fetchedAt: Date())
        XCTAssertEqual(out.first.map { hhmm($0.arrival.scheduled) }, "9:22")
        XCTAssertEqual(out.first?.legs.count, 1, "no walking legs when the stops are the places")
    }

    /// A 25:10 trip belongs to the day before and leaves at 1:10 the next morning.
    func testTripAfterMidnightBelongsToThePreviousServiceDay() throws {
        var idx = try index()
        idx.services["night"] = RegionalIndex.Service(days: "1111111", start: "20260101", end: "20271231", added: [], removed: [])
        let s = try stop(idx, "201443")
        let ev = [RegionalStopEvent(tripID: "late", routeID: "8159", headsign: nil, serviceID: "night", arrival: 25 * 3600 + 600,
                                    departure: 25 * 3600 + 600, sequence: 1, canBoard: true, canAlight: false)]
        let deps = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2026, 12, 24, 1, 0), window: 3600)
        XCTAssertEqual(deps.count, 1)
        XCTAssertEqual(hhmm(deps[0].time.scheduled), "1:10")
        XCTAssertEqual(deps[0].trip?.serviceDate, "20261223")
        XCTAssertEqual(deps[0].trip?.startTime, "25:10")
    }

    /// GTFS times count from "noon minus 12 hours", so an 8:00 trip is 8:00 even on the day clocks change.
    func testDaylightSavingDays() throws {
        var idx = try index()
        idx.services["all"] = RegionalIndex.Service(days: "1111111", start: "20260101", end: "20271231", added: [], removed: [])
        let s = try stop(idx, "201443")
        let ev = [RegionalStopEvent(tripID: "t", routeID: "8159", headsign: nil, serviceID: "all", arrival: 8 * 3600,
                                    departure: 8 * 3600, sequence: 1, canBoard: true, canAlight: false)]
        for (m, d) in [(3, 14), (11, 7)] {   // 2027 spring forward, 2027 fall back
            let deps = try RegionalSchedule.departures(at: s, events: ev, index: idx, now: ct(2027, m, d, 6), window: 4 * 3600)
            XCTAssertEqual(deps.map { hhmm($0.time.scheduled) }, ["8:00"], "2027-\(m)-\(d)")
        }
    }

    /// Live times only from this agency's feed, only for the same trip id and service day.
    func testRegionalLiveTimesByTripIDAndDay() throws {
        let idx = try index()
        let church = RegionalSchedule.Candidate(stop: try stop(idx, "201443"), events: try events("201443"), walkSeconds: 0, walkMeters: 0)
        let library = RegionalSchedule.Candidate(stop: try stop(idx, "201449"), events: try events("201449"), walkSeconds: 0, walkMeters: 0)
        let now = ct(2026, 12, 23, 6, 55)
        let plan = try XCTUnwrap(RegionalSchedule.directTrips(from: [church], to: [library], from: church.stop.coordinate,
                                                              to: library.stop.coordinate, index: idx, time: now, fetchedAt: now).first)
        let trip = try XCTUnwrap(plan.legs[0].trip)
        let late = plan.legs[0].departure.scheduled.addingTimeInterval(240)
        func feed(_ id: String, _ date: String?) -> RealtimeFeed {
            RealtimeFeed(timestamp: now, trips: [RealtimeTrip(tripID: id, routeID: nil, startDate: date, cancelled: false, added: false,
                stops: [RealtimeStopTime(stopID: "201443", sequence: 1, arrival: nil, departure: late, arrivalDelay: nil, departureDelay: 240, skipped: false)])])
        }

        var it = plan
        LiveOverlay.apply(feed: feed(trip.agencyTripID, "20261223"), agencyTag: "rg-rides", receivedAt: now, to: &it)
        XCTAssertEqual(it.legs[0].departure.label(at: now), .live)
        XCTAssertEqual(it.legs[0].departure.delayMinutes(at: now), 4)
        XCTAssertEqual(it.legs[0].departure.source, .agency)

        var other = plan
        LiveOverlay.apply(feed: feed(trip.agencyTripID, "20261223"), agencyTag: "rg-wrta", receivedAt: now, to: &other)
        XCTAssertEqual(other, plan, "another agency's feed never touches this trip")

        var wrongDay = plan
        LiveOverlay.apply(feed: feed(trip.agencyTripID, "20261222"), agencyTag: "rg-rides", receivedAt: now, to: &wrongDay)
        XCTAssertEqual(wrongDay, plan, "same trip id on another day stays Scheduled")

        // Old feed: Scheduled again after the source's limit.
        XCTAssertEqual(it.legs[0].departure.label(at: now.addingTimeInterval(LiveSource.agency.maxAge + 1)), .scheduled)
    }

    func testBadFilesThrow() {
        XCTAssertThrowsError(try RegionalIndex.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try RegionalIndex.decode(Data("<html>".utf8)))
        XCTAssertThrowsError(try RegionalStopEvent.decodeFile(Data("[1,2]".utf8)))
        var idx = try? index()
        idx?.timeZone = "Mars/Olympus"
        if let idx, let s = idx.stops.first {
            XCTAssertThrowsError(try RegionalSchedule.departures(at: s, events: [], index: idx, now: Date()))
        }
    }
}
