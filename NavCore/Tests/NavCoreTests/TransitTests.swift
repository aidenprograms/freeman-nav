import Foundation
import XCTest
@testable import NavCore

/// Transit planning and live times. Fixtures are real Transitous plans for the 12 test trips
/// (Wed 2026-12-23, checked against the agencies' own GTFS files), plus real live samples
/// saved on 2026-12-22.
final class TransitTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/transit"))
        return try Data(contentsOf: url)
    }

    func plan(_ name: String, fetchedAt: Date = ISODate.parse("2026-12-23T13:00:00Z")!) throws -> [TransitItinerary] {
        try TransitousDecoder.itineraries(fixture("plan-\(name).json"), fetchedAt: fetchedAt)
    }

    func date(_ s: String) -> Date { ISODate.parse(s)! }
    let eastern = TimeZone(identifier: "America/New_York")!
    let central = TimeZone(identifier: "America/Chicago")!

    // MARK: ids and dates

    func testTripIDs() {
        let t = TransitTripID("20261223_09:35_us-ma-MBTA_NorthFall26WKDYBase-882029-1211")!
        XCTAssertEqual(t.serviceDate, "20261223")
        XCTAssertEqual(t.feed, .mbta)
        XCTAssertEqual(t.agencyTripID, "NorthFall26WKDYBase-882029-1211")
        // Metra ids contain underscores; trips after midnight start past 24:00.
        let m = TransitTripID("20261222_24:15_us-il-Metra_BNSF_BN1305_V1_B")!
        XCTAssertEqual(m.feed, .metra)
        XCTAssertEqual(m.agencyTripID, "BNSF_BN1305_V1_B")
        XCTAssertEqual(m.startTime, "24:15")
        XCTAssertTrue(TransitTripID("20261223_02:11_us-ma-MBTA_NONREV-1580852551")!.isNonRevenue)
        XCTAssertFalse(TransitTripID("20261223_02:11_us-il-Pace_NONREV-1")!.isNonRevenue)
        XCTAssertNil(TransitTripID("80151500"))
        XCTAssertNil(TransitTripID("2026122_09:35_us-ma-MBTA_1"))
        XCTAssertEqual(TransitStopID("us-il-CTA_30375")?.agencyStopID, "30375")
        XCTAssertNil(TransitStopID("_x"))
    }

    func testISODates() {
        XCTAssertEqual(date("2026-12-23T14:02:00Z").timeIntervalSince1970, 1_798_034_520)
        XCTAssertEqual(date("2026-12-22T20:48:58-05:00"), date("2026-12-23T01:48:58Z"))
        XCTAssertEqual(date("2026-12-23T14:02:00.5Z").timeIntervalSince1970, 1_798_034_520.5)
        XCTAssertNil(ISODate.parse("2026-12-23T14:02:00"))   // no zone: refuse to guess
        XCTAssertNil(ISODate.parse("2026-13-23T14:02:00Z"))
        XCTAssertNil(ISODate.parse("soon"))
    }

    // MARK: the 12 trips

    func testAllTwelveTripsDecode() throws {
        let expect: [(String, TransitFeed?, String)] = [
            ("boston-subway", .mbta, "Downtown Crossing"), ("commuter-rail", .mbta, "North Station"),
            ("worcester", .mbta, "Back Bay"), ("springfield-ma", nil, "Springfield"), ("cape-cod", nil, "Hyannis"),
            ("cta-train", .cta, ""), ("cta-bus", .cta, ""), ("metra", .metra, "Chicago Union Station"),
            ("pace", .pace, "Des Plaines"), ("champaign", .amtrak, "Champaign"), ("carbondale", .amtrak, "Carbondale"),
            ("effingham-chicago", .amtrak, "Effingham"),
        ]
        for (name, feed, from) in expect {
            let its = try plan(name)
            XCTAssertFalse(its.isEmpty, name)
            let first = try XCTUnwrap(its[0].transitLegs.first, name)
            if let feed { XCTAssertEqual(first.trip?.feed, feed, name) }
            if !from.isEmpty { XCTAssertTrue(first.from.name.contains(from), "\(name): \(first.from.name)") }
            for it in its {
                XCTAssertFalse(it.legs.isEmpty, name)
                for leg in it.legs {
                    XCTAssertLessThanOrEqual(leg.departure.scheduled, leg.arrival.scheduled, name)
                    // These plans were asked for without live data: nothing may claim to be live.
                    XCTAssertEqual(leg.departure.label(at: it.fetchedAt), .scheduled, name)
                    if leg.isTransit { XCTAssertNotNil(leg.trip, name) }
                }
            }
        }
    }

    func testEffinghamToChicagoMatchesAmtrakSchedule() throws {
        let leg = try XCTUnwrap(plan("effingham-chicago")[0].transitLegs.first)
        XCTAssertEqual(leg.route.tripShortName, "392")
        XCTAssertEqual(leg.from.timeZone, "America/Chicago")
        // Amtrak's GTFS: 17:54 at Effingham, 21:45 at Chicago Union Station (Central).
        XCTAssertEqual(TransitClock.format(leg.departure.scheduled, zone: leg.from.timeZone, deviceZone: central), "5:54 PM")
        XCTAssertEqual(TransitClock.format(leg.arrival.scheduled, zone: leg.to.timeZone, deviceZone: central), "9:45 PM")
        // A phone still on Boston time sees the zone spelled out.
        XCTAssertEqual(TransitClock.format(leg.departure.scheduled, zone: leg.from.timeZone, deviceZone: eastern), "5:54 PM CT")
        XCTAssertEqual(leg.route.displayName, "Illini")  // Amtrak names the route; the number is the train
    }

    func testWalkingStepsAndPath() throws {
        let it = try plan("boston-subway")[0]
        let walk = try XCTUnwrap(it.legs.first { !$0.isTransit && !$0.steps.isEmpty })
        XCTAssertGreaterThan(walk.steps.reduce(0) { $0 + $1.meters }, 0)
        let ride = try XCTUnwrap(it.transitLegs.first)
        XCTAssertGreaterThan(ride.path.count, 2)
        XCTAssertEqual(ride.route.color?.lowercased(), "da291c") // Red Line
        XCTAssertFalse(ride.intermediateStops.isEmpty)
    }

    func testTransfersCount() throws {
        let worcester = try plan("worcester")
        XCTAssertEqual(worcester[0].transfers, 1)   // commuter rail, then a Peter Pan bus
        XCTAssertEqual(worcester[1].transfers, 0)   // the direct train
    }

    // MARK: live times from Transitous

    func testTransitousLiveTimesAndTheirAge() throws {
        let fetched = date("2026-12-23T02:12:00Z")
        let its = try TransitousDecoder.itineraries(fixture("plan-live-mbta.json"), fetchedAt: fetched)
        // The first answer was an MBTA non-revenue move; nobody can board it, so it is gone.
        XCTAssertEqual(its.count, 3)
        XCTAssertFalse(its.contains { $0.legs.contains { $0.trip?.isNonRevenue == true } })
        let leg = try XCTUnwrap(its[0].transitLegs.first)
        XCTAssertEqual(leg.departure.label(at: fetched), .live)
        XCTAssertEqual(leg.departure.delayMinutes(at: fetched), 1)
        XCTAssertEqual(leg.departure.shown(at: fetched), date("2026-12-23T02:20:00Z"))
        // Three minutes later, with no refresh, the same data is too old to call live.
        let later = fetched.addingTimeInterval(180)
        XCTAssertEqual(leg.departure.label(at: later), .scheduled)
        XCTAssertEqual(leg.departure.shown(at: later), date("2026-12-23T02:19:00Z"))
    }

    func testStopTimesRefreshMatchesByTripIDOnly() throws {
        let fetched = date("2026-12-23T02:12:00Z")
        let board = try TransitousDecoder.stopTimes(fixture("stoptimes-dwnxg.json"), fetchedAt: fetched)
        XCTAssertFalse(board.contains { $0.trip?.isNonRevenue == true })
        let scheduledOnly = try XCTUnwrap(board.first { $0.trip?.agencyTripID == "80151658" })
        XCTAssertEqual(scheduledOnly.time.label(at: fetched), .scheduled) // NO_RT_DATA
        // An itinerary riding 80151802 from Downtown Crossing gets its live time…
        var it = try XCTUnwrap(TransitousDecoder.itineraries(fixture("plan-live-mbta.json"), fetchedAt: fetched.addingTimeInterval(-600)).first)
        it.legs[it.legs.firstIndex(where: \.isTransit)!].trip = TransitTripID("20261222_20:43_us-ma-MBTA_80151802")
        it.legs[it.legs.firstIndex(where: \.isTransit)!].departure = TransitTime(scheduled: date("2026-12-23T02:08:00Z"))
        LiveOverlay.apply(stopTimes: board, to: &it)
        let leg = try XCTUnwrap(it.transitLegs.first)
        XCTAssertEqual(leg.departure.label(at: fetched), .live)
        XCTAssertEqual(leg.departure.delayMinutes(at: fetched), 4)
        // …but a different trip at the same stop and minute never does.
        var other = it
        other.legs[other.legs.firstIndex(where: \.isTransit)!].trip = TransitTripID("20261222_20:43_us-ma-MBTA_99999999")
        other.legs[other.legs.firstIndex(where: \.isTransit)!].departure = TransitTime(scheduled: date("2026-12-23T02:08:00Z"))
        LiveOverlay.apply(stopTimes: board, to: &other)
        XCTAssertEqual(other.transitLegs[0].departure.label(at: fetched), .scheduled)
    }

    // MARK: MBTA V3 through the Worker: gaps, tracks, cancellations

    func mbtaReport(cancelled: Bool = false, skippedBoarding: Bool = false, age: Int = 5) -> Data {
        """
        {"agency":"mbta","source":"MBTA V3 API","fetchedAt":1797602000,"ageSec":\(age),"feedTime":null,"stale":false,
         "trips":[{"tripId":"NorthFall26WKDYBase-882029-1211","cancelled":\(cancelled),"stops":[
           {"stopId":"BNT-0000-05","arr":null,"dep":1798036620,"skipped":\(skippedBoarding),"estimated":true,"track":"5"},
           {"stopId":"ER-0168-S","arr":1798038600,"dep":1798038660,"skipped":false,"estimated":true,"track":null}]}]}
        """.data(using: .utf8)!
    }

    func testMBTAFillsGapsAndAddsTrack() throws {
        var it = try plan("commuter-rail")[0]
        let now = date("2026-12-23T14:20:00Z")
        LiveOverlay.apply(mbta: try WorkerReport.decode(mbtaReport()), receivedAt: now, to: &it)
        let leg = try XCTUnwrap(it.transitLegs.first)
        XCTAssertEqual(leg.from.track, "5")                       // platform BNT-0000-05 inside station stop BNT-0000
        XCTAssertEqual(leg.departure.label(at: now), .live)
        XCTAssertEqual(leg.departure.source, .mbta)
        XCTAssertEqual(leg.departure.delayMinutes(at: now), 2)    // 9:37 instead of 9:35
        XCTAssertEqual(leg.arrival.delayMinutes(at: now), 2)
    }

    func testMBTAOldReportIsNotLive() throws {
        var it = try plan("commuter-rail")[0]
        let now = date("2026-12-23T14:20:00Z")
        LiveOverlay.apply(mbta: try WorkerReport.decode(mbtaReport(age: 200)), receivedAt: now, to: &it)
        XCTAssertEqual(it.transitLegs[0].departure.label(at: now), .scheduled)
    }

    func testCancelledTripAndSkippedStop() throws {
        var it = try plan("commuter-rail")[0]
        let now = date("2026-12-23T14:20:00Z")
        LiveOverlay.apply(mbta: try WorkerReport.decode(mbtaReport(cancelled: true)), receivedAt: now, to: &it)
        XCTAssertTrue(it.transitLegs[0].cancelled)
        XCTAssertEqual(it.transitLegs[0].departure.label(at: now), .cancelled)
        XCTAssertTrue(it.hasCancelledLeg)
        var it2 = try plan("commuter-rail")[0]
        LiveOverlay.apply(mbta: try WorkerReport.decode(mbtaReport(skippedBoarding: true)), receivedAt: now, to: &it2)
        XCTAssertEqual(it2.transitLegs[0].departure.label(at: now), .skipped)
    }

    // MARK: GTFS-realtime (Pace direct, Metra through the Worker)

    func testPaceFeedDecodes() throws {
        let f = try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb"))
        XCTAssertEqual(f.timestamp, Date(timeIntervalSince1970: 1_797_991_986))
        XCTAssertEqual(f.trips.count, 6)
        XCTAssertEqual(f.trips.filter(\.cancelled).map(\.tripID), ["15971727", "15948422"])
        let t = f.trips[0]
        XCTAssertEqual(t.tripID, "15992470")
        XCTAssertEqual(t.startDate, "20261222")
        XCTAssertEqual(t.stops.first?.stopID, "354w0975")
        XCTAssertEqual(t.stops.first?.departure, Date(timeIntervalSince1970: 1_797_992_050))
        XCTAssertNil(t.stops.first?.arrival)                      // Pace sends time 0 here: "no time"
        // Skimming for chosen trips gives the same trips.
        let some = try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb"), onlyTrips: ["15972351", "nope"])
        XCTAssertEqual(some.trips, [f.trips[2]])
    }

    func testBadFeedsThrowAndNeverCrash() throws {
        let good = try fixture("pace-tripupdates.pb")
        XCTAssertThrowsError(try RealtimeFeedDecoder.decode(good.prefix(good.count - 9)))
        XCTAssertThrowsError(try RealtimeFeedDecoder.decode(Data("<html>down</html>".utf8)))
        XCTAssertThrowsError(try RealtimeFeedDecoder.decode(Data()))
        // A huge declared length must not crash.
        XCTAssertThrowsError(try RealtimeFeedDecoder.decode(Data([0x0a, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f])))
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var junk = [UInt8](good.prefix(64))
            for _ in 0..<8 { junk[Int.random(in: 1..<junk.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            _ = try? RealtimeFeedDecoder.decode(Data(junk))
        }
    }

    /// A Pace leg on the trip the sample feed knows (15992470, 2026-12-22, stops 354w0975 -> 390w0050).
    func paceItinerary(serviceDate: String = "20261222") throws -> TransitItinerary {
        var it = try plan("pace")[0]
        let i = it.legs.firstIndex(where: \.isTransit)!
        it.legs[i].trip = TransitTripID("\(serviceDate)_19:30_us-il-Pace_15992470")
        it.legs[i].from.stopID = TransitStopID("us-il-Pace_354w0975")
        it.legs[i].to.stopID = TransitStopID("us-il-Pace_390w0050")
        it.legs[i].departure = TransitTime(scheduled: date("2026-12-23T02:13:00Z"))
        it.legs[i].arrival = TransitTime(scheduled: date("2026-12-23T02:52:00Z"))
        return it
    }

    func testPaceLiveTimesByTripID() throws {
        var it = try paceItinerary()
        let got = date("2026-12-23T02:14:10Z")
        LiveOverlay.apply(feed: try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb")), source: .pace, receivedAt: got, to: &it)
        let leg = it.transitLegs[0]
        XCTAssertEqual(leg.departure.label(at: got), .live)
        XCTAssertEqual(leg.departure.live, Date(timeIntervalSince1970: 1_797_992_050))
        XCTAssertEqual(leg.arrival.live, Date(timeIntervalSince1970: 1_797_994_410))
        XCTAssertEqual(leg.departure.updatedAt, Date(timeIntervalSince1970: 1_797_991_986)) // the feed's own time
        // The feed was 64 s old when fetched; three more minutes and it is not live any more.
        XCTAssertEqual(leg.departure.label(at: got.addingTimeInterval(150)), .scheduled)
    }

    func testSameTripIDOnAnotherDayStaysScheduled() throws {
        var it = try paceItinerary(serviceDate: "20261223")
        let got = date("2026-12-23T01:33:30Z")
        LiveOverlay.apply(feed: try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb")), source: .pace, receivedAt: got, to: &it)
        XCTAssertEqual(it.transitLegs[0].departure.label(at: got), .scheduled)
    }

    func testPaceCancelledTrip() throws {
        var it = try paceItinerary()
        let i = it.legs.firstIndex(where: \.isTransit)!
        it.legs[i].trip = TransitTripID("20261222_19:30_us-il-Pace_15971727")
        LiveOverlay.apply(feed: try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb")), source: .pace, receivedAt: date("2026-12-23T01:33:30Z"), to: &it)
        XCTAssertTrue(it.transitLegs[0].cancelled)
    }

    func testOtherAgencyFeedsNeverTouchALeg() throws {
        var it = try plan("cape-cod")[0]          // Peter Pan: no live source
        let before = it
        LiveOverlay.apply(feed: try RealtimeFeedDecoder.decode(fixture("pace-tripupdates.pb")), source: .pace, receivedAt: date("2026-12-23T15:00:00Z"), to: &it)
        LiveOverlay.apply(mbta: try WorkerReport.decode(mbtaReport()), receivedAt: date("2026-12-23T15:00:00Z"), to: &it)
        XCTAssertEqual(it, before)
    }

    // MARK: Amtraker (unofficial)

    func testAmtrakerMatchesTrainNumberAndScheduledTime() throws {
        let trains = try AmtrakerTrain.decode(fixture("amtraker-392.json"))
        XCTAssertEqual(trains.first?.id, "392-22")
        // The plan's train 392 runs on the 23rd; the sample is the 22nd's: same number, another train.
        var tomorrow = try plan("effingham-chicago")[0]
        LiveOverlay.apply(amtraker: trains, receivedAt: date("2026-12-22T23:59:00Z"), to: &tomorrow)
        XCTAssertNil(tomorrow.transitLegs[0].departure.live)
        // The 22nd's leg (scheduled 17:54 CST) gets the live 17:56, marked unofficial.
        var today = try plan("effingham-chicago")[0]
        let i = today.legs.firstIndex(where: \.isTransit)!
        today.legs[i].departure = TransitTime(scheduled: date("2026-12-22T23:54:00Z"))
        today.legs[i].arrival = TransitTime(scheduled: date("2026-12-23T03:45:00Z"))
        let got = date("2026-12-23T01:50:00Z")
        LiveOverlay.apply(amtraker: trains, receivedAt: got, to: &today)
        let leg = today.transitLegs[0]
        XCTAssertEqual(leg.departure.source, .amtraker)
        XCTAssertTrue(leg.departure.source!.isUnofficial)
        XCTAssertEqual(leg.departure.live, date("2026-12-22T23:56:00Z"))
        XCTAssertEqual(leg.arrival.live, date("2026-12-23T03:39:00Z"))
    }

    func testAmtrakerNeverReplacesTransitousLive() throws {
        var it = try plan("effingham-chicago")[0]
        let i = it.legs.firstIndex(where: \.isTransit)!
        let now = date("2026-12-23T01:50:00Z")
        it.legs[i].departure = TransitTime(scheduled: date("2026-12-22T23:54:00Z"))
        it.legs[i].departure.setLive(date("2026-12-22T23:55:00Z"), source: .transitous, updatedAt: now)
        LiveOverlay.apply(amtraker: try AmtrakerTrain.decode(fixture("amtraker-392.json")), receivedAt: now, to: &it)
        XCTAssertEqual(it.transitLegs[0].departure.source, .transitous)
        XCTAssertEqual(try AmtrakerTrain.decode(Data("[]".utf8)), [])
        XCTAssertThrowsError(try AmtrakerTrain.decode(Data("<html>".utf8)))
    }

    // MARK: CTA (stop boards only)

    func testCTABoardByRouteAndStop() throws {
        let json = """
        {"agency":"cta-train","source":"CTA Train Tracker","fetchedAt":1797990895,"ageSec":10,"feedTime":1797990895,"stale":false,
         "departures":[
          {"tripId":null,"run":"315","route":"Pink","headsign":"54th/Cermak","stopId":"30074","time":1797990929,"live":true,"delayed":false,"cancelled":false,"track":null},
          {"tripId":null,"run":"015","route":"G","headsign":"Harlem/Lake","stopId":"30075","time":1797991111,"live":true,"delayed":false,"cancelled":false,"track":null},
          {"tripId":null,"run":"717","route":"Pink","headsign":"54th/Cermak","stopId":"30074","time":1797991300,"live":false,"delayed":false,"cancelled":false,"track":null}]}
        """
        let r = try WorkerReport.decode(Data(json.utf8))
        let got = Date(timeIntervalSince1970: 1_797_990_905)
        let pink = StopBoard.departures(r, receivedAt: got, route: "pink", now: got)
        XCTAssertEqual(pink.map(\.headsign), ["54th/Cermak", "54th/Cermak"])
        XCTAssertTrue(pink[0].isLive(at: got))
        XCTAssertFalse(pink[1].isLive(at: got))                    // schedule-based prediction
        XCTAssertFalse(pink[0].isLive(at: got.addingTimeInterval(200)))
        let leg = try XCTUnwrap(plan("cta-train")[0].transitLegs.first)
        XCTAssertEqual(StopBoard.ctaRoute(for: leg), "Blue")
        XCTAssertEqual(leg.departure.label(at: got), .scheduled)   // never attached to the planned trip
    }

    func testCTAAlerts() throws {
        let a = try CTAAlerts.decode(fixture("cta-alerts.json"))
        XCTAssertEqual(a.count, 6)
        XCTAssertEqual(a[0].header, "Temporary Bus Stop Change")
    }

    // MARK: transfers

    func testMissedAndTightTransfers() throws {
        var it = try plan("worcester")[0]                         // train to South Station, then a bus
        let legs = it.legs.indices.filter { it.legs[$0].isTransit }
        let now = it.legs[legs[0]].departure.scheduled
        XCTAssertEqual(TransferCheck.warnings(it, now: now), [])  // on paper it always fits
        let busDep = it.legs[legs[1]].departure.scheduled
        it.legs[legs[0]].arrival.setLive(busDep.addingTimeInterval(120), source: .mbta, updatedAt: now)
        guard case .missed(let i, let short)? = TransferCheck.warnings(it, now: now).first else { return XCTFail("expected missed") }
        XCTAssertEqual(i, legs[1])
        XCTAssertGreaterThanOrEqual(short, 120)
        var cancelledNext = try plan("worcester")[0]
        cancelledNext.legs[legs[1]].departure.cancelled = true
        XCTAssertEqual(TransferCheck.warnings(cancelledNext, now: now), [.cancelled(legIndex: legs[1])])
    }

    // MARK: showing times

    func testClockAcrossMidnightAndZones() {
        let late = date("2026-12-24T05:15:00Z")                  // 12:15 AM Thursday in Boston
        XCTAssertEqual(TransitClock.format(late, zone: "America/New_York", deviceZone: eastern, reference: date("2026-12-23T23:00:00Z")), "Thu 12:15 AM")
        XCTAssertEqual(TransitClock.format(late, zone: "America/New_York", deviceZone: eastern, reference: late), "12:15 AM")
        XCTAssertEqual(TransitClock.format(late, zone: "America/Chicago", deviceZone: eastern), "11:15 PM CT")
        XCTAssertEqual(TransitClock.format(date("2026-07-01T16:00:00Z"), zone: "America/Chicago", deviceZone: central), "11:00 AM")
        let now = date("2026-12-23T14:00:00Z")
        XCTAssertEqual(TransitClock.countdown(to: now.addingTimeInterval(20), now: now), "Now")
        XCTAssertEqual(TransitClock.countdown(to: now.addingTimeInterval(4 * 60 + 10), now: now), "4 min")
        XCTAssertEqual(TransitClock.countdown(to: now.addingTimeInterval(65 * 60), now: now), "1 h 05 min")
        XCTAssertEqual(TransitClock.countdown(to: now.addingTimeInterval(-90), now: now), "Departed")
    }

    func testBadPlanJSONIsAnError() {
        XCTAssertThrowsError(try TransitousDecoder.itineraries(Data("<html>".utf8), fetchedAt: Date()))
        XCTAssertThrowsError(try TransitousDecoder.itineraries(Data(#"{"itineraries":[{"legs":[{"mode":"BUS"}]}]}"#.utf8), fetchedAt: Date()))
        XCTAssertEqual(try TransitousDecoder.itineraries(Data(#"{"itineraries":[]}"#.utf8), fetchedAt: Date()), [])
    }

    func testMBTAAlertFromWorker() throws {
        let json = #"{"agency":"mbta","source":"mbta-v3","fetchedAt":1798034520,"ageSec":0,"stale":false,"alerts":[{"id":"6123","header":"Red Line delays","description":"Signal problem","severity":"severe","routes":["Red"],"stops":[],"url":null},{"id":"7","header":"Elevator out","severity":"odd","routes":["Red"],"stops":[]}]}"#
        let r = try WorkerReport.decode(Data(json.utf8))
        let alerts = (r.alerts ?? []).map(TransitAlert.init(mbta:))
        XCTAssertEqual(alerts.map(\.id), ["mbta-6123", "mbta-7"])
        XCTAssertEqual(alerts[0].severity, .severe)
        XCTAssertEqual(alerts[0].details, "Signal problem")
        XCTAssertEqual(alerts[1].severity, .info)
    }

    /// The trip's arrival follows the last ride's live time plus the walk after it, and is never Live on its own.
    func testExpectedArrivalFollowsLastRide() throws {
        var it = try XCTUnwrap(plan("boston-subway").first)
        let ride = try XCTUnwrap(it.legs.lastIndex(where: \.isTransit))
        XCTAssertLessThan(ride, it.legs.count - 1, "fixture ends with a walk")
        let walk = it.arrival.scheduled.timeIntervalSince(it.legs[ride].arrival.scheduled)
        let now = it.legs[ride].departure.scheduled

        // Scheduled ride: scheduled arrival.
        XCTAssertEqual(it.expectedArrival(at: now).label(at: now), .scheduled)
        XCTAssertEqual(it.expectedArrival(at: now).shown(at: now), it.arrival.scheduled)

        // Live and 3 minutes late: arrival is 3 minutes later and Live.
        it.legs[ride].arrival.live = it.legs[ride].arrival.scheduled.addingTimeInterval(180)
        it.legs[ride].arrival.source = .transitous
        it.legs[ride].arrival.updatedAt = now
        let e = it.expectedArrival(at: now)
        XCTAssertEqual(e.label(at: now), .live)
        XCTAssertEqual(e.shown(at: now), it.legs[ride].arrival.live!.addingTimeInterval(walk))
        XCTAssertEqual(e.delayMinutes(at: now), 3)

        // The same report 10 minutes later is too old: back to Scheduled.
        let later = now.addingTimeInterval(600)
        XCTAssertEqual(it.expectedArrival(at: later).label(at: later), .scheduled)
        XCTAssertEqual(it.expectedArrival(at: later).shown(at: later), it.arrival.scheduled)
    }
}
