import Foundation
import XCTest
@testable import NavCore

/// Just Ride, trains and Wikipedia stories, with real roads, real timetables and real articles
/// (Fixtures/wiki/stories.json, made by tools/wikistories with the app's own code).
final class RideTests: XCTestCase {
    static let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static let repo = here.appendingPathComponent("../../..").standardized

    static func data(_ p: String) throws -> Data { try Data(contentsOf: here.appendingPathComponent("Fixtures/" + p)) }
    static func own() throws -> [Story] {
        let dist = repo.appendingPathComponent("stories/dist")
        let m = try StoryManifest.decode(Data(contentsOf: dist.appendingPathComponent("manifest.json")))
        return try m.regions.flatMap { try StoryRegionFile.decode(Data(contentsOf: dist.appendingPathComponent("\($0.id).json"))).stories }
    }
    static func wiki() throws -> [Story] {
        let covered = WikiStories.covered(by: try own())
        return try JSONDecoder().decode([Story].self, from: data("wiki/stories.json")).filter { !covered.contains($0.title) }
    }

    /// What the phone has downloaded so far: squares ahead, one every 5 seconds, only while there's signal.
    struct Downloads {
        var all: [Story], signal: (Double) -> Bool
        var have: Set<WikiCell> = [], next = 0.0
        mutating func step(at t: Double, wanted: [WikiCell]) -> [Story] {
            guard t >= next, signal(t), let c = wanted.first(where: { !have.contains($0) }) else { return [] }
            have.insert(c); next = t + 5
            return all.filter { WikiCell(containing: $0.coordinate) == c }
        }
    }

    struct Result { var name: String; var minutes: Double; var told: [String]; var first: Double?; var silence: Double; var reasons: [String]; var overlaps = 0 }

    /// Plays stories on a timeline the way the app does. `at` gives the position each second: nil = no GPS fix.
    func ride(_ name: String, seconds: Int, own: [Story], wiki: [Story], signal: @escaping (Double) -> Bool = { _ in true }, rail: [RailLine] = [],
              memory: StoryMemory = StoryMemory(), startAt: Double = 0, durations: EstimatedStoryDurations = EstimatedStoryDurations(),
              at: (Int) -> (c: Coordinate, v: Double, course: Double?)?) -> (Result, RideDirector) {
        var d = RideDirector(stories: own, memory: memory, durations: durations)
        var matcher = RailMatcher(lines: rail)
        var dl = Downloads(all: wiki, signal: signal)
        var last: (c: Coordinate, v: Double, course: Double?, t: Int)?
        var until: Double?, told: [String] = [], quietFrom = 0.0, silence = 0.0, first: Double?, log = StoryDecisionLog()
        for i in 0..<seconds {
            if let p = at(i) { last = (p.c, p.v, p.course, i); matcher.add(p.c, accuracy: 10) }
            guard let l = last else { continue }
            d.add(dl.step(at: Double(i), wanted: WikiCell.ahead(of: l.c, course: l.course, reach: max(12_000, l.v * 2400))))
            let now = startAt + Double(i)
            if let u = until, now >= u { d.playbackFinished(at: u); until = nil; quietFrom = u - startAt }
            for c in d.tick(RideTick(time: now, coordinate: l.c, fixAge: Double(i - l.t), speed: l.v, course: l.course, rail: matcher.match)) {
                switch c {
                case .play(let p):
                    XCTAssertNil(until, "\(name): two stories at once")
                    until = now + d.durations.durations(p.story, p.version).reduce(0, +)
                    silence = max(silence, Double(i) - quietFrom); first = first ?? Double(i)
                    told.append(p.story.id)
                default: until = nil
                }
            }
            log.note(d.quiet.plainWords, at: now)
            if d.shouldStop { break }
        }
        if until == nil { silence = max(silence, Double(seconds) - quietFrom) }
        XCTAssertEqual(Set(told).count, told.count, "\(name): repeated a story")
        return (Result(name: name, minutes: Double(seconds) / 60, told: told, first: first, silence: silence / 60, reasons: log.entries.map(\.text)), d)
    }

    func drive(_ fixture: String) throws -> (line: Polyline, seconds: Int) {
        let d = try JSONDecoder().decode(StoryDriveTests.Drive.self, from: Self.data("drives/\(fixture).json"))
        return (Polyline(d.steps.flatMap { $0.coords.map { Coordinate(lat: $0[0], lon: $0[1]) } }), Int(d.seconds))
    }

    func rideAlong(_ fixture: String, _ name: String, own: [Story], wiki: [Story], signal: @escaping (Double) -> Bool = { _ in true }) throws -> Result {
        let (line, n) = try drive(fixture)
        let v = line.length / Double(n)
        return ride(name, seconds: n, own: own, wiki: wiki, signal: signal) { i in
            let a = Double(i) * v
            return (line.coordinate(at: a), v, line.bearing(from: max(0, a - 5), to: min(line.length, a + 5)))
        }.0
    }

    func leg(_ plan: String, mode: TransitMode) throws -> TransitLeg {
        let its = try TransitousDecoder.itineraries(Self.data("transit/\(plan).json"), fetchedAt: Date(timeIntervalSince1970: 0))
        return try XCTUnwrap(its.flatMap(\.legs).first { $0.mode == mode })
    }

    /// A planned train: the director on the train's own line, with position from the timetable when there's no GPS.
    func train(_ name: String, _ leg: TransitLeg, own: [Story], wiki: [Story], gps: Bool) throws -> Result {
        let t0 = leg.departure.scheduled, n = Int(leg.arrival.scheduled.timeIntervalSince(t0))
        var where_ = try XCTUnwrap(TimetablePosition(leg: leg, now: t0)), truth = where_
        var c = StoryConfig(); c.level = .more; c.mode = "rail"; c.gap = 120
        var d = StoryDirector(stories: own + wiki, config: c)
        let start = t0.timeIntervalSince1970
        d.setRoute(where_.line, destination: nil, at: start)
        var until: Double?, told: [String] = [], quietFrom = start, silence = 0.0, first: Double?
        for i in 0..<n {
            let now = start + Double(i)
            let real = truth.position(at: now, fix: nil, fixAge: 999, accuracy: 0, speed: 0)
            let p = where_.position(at: now, fix: gps ? where_.line.coordinate(at: real.along) : nil, fixAge: 0, accuracy: 10, speed: real.speed)
            XCTAssertEqual(p.estimated, !gps)
            if let u = until, now >= u { d.playbackFinished(at: u); until = nil; quietFrom = u }
            let w = StoryGuidanceWindow(nextDirectionIn: nil, nextManeuverIn: nil, nextManeuverComplex: false, upcomingStep: 0, isOffRoute: false)
            for cmd in d.tick(StoryTick(time: now, along: p.along, speed: p.speed, course: nil, window: w, remainingTime: where_.arrival - now)) {
                if case .play(let p) = cmd {
                    until = now + d.durations.durations(p.story, p.version).reduce(0, +)
                    silence = max(silence, now - quietFrom); first = first ?? Double(i); told.append(p.story.id)
                }
            }
        }
        if until == nil { silence = max(silence, start + Double(n) - quietFrom) }
        return Result(name: name, minutes: Double(n) / 60, told: told, first: first, silence: silence / 60, reasons: [])
    }

    // MARK: The rides in the release checklist

    func testEveryRideHasStories() throws {
        let own = try Self.own(), wiki = try Self.wiki()
        var rows: [Result] = []
        rows.append(try rideAlong("mtcarmel-princeton", "Mount Carmel to Princeton, Just Ride", own: own, wiki: wiki))
        rows.append(try rideAlong("mtcarmel-evansville-il1", "Mount Carmel to Evansville, Just Ride", own: own, wiki: wiki))
        rows.append(try rideAlong("rural-illinois", "Rural Illinois outside our regions, Just Ride", own: own, wiki: wiki))
        rows.append(try rideAlong("rural-illinois", "Rural Illinois, signal lost after 2 minutes", own: own, wiki: wiki, signal: { $0 < 120 }))
        rows.append(try rideAlong("mtcarmel-princeton", "Mount Carmel to Princeton, never any signal", own: own, wiki: wiki, signal: { _ in false }))
        rows.append(try rideAlong("boston-loop", "Boston city driving, Just Ride", own: own, wiki: wiki))
        rows.append(try rideAlong("cambridge-wellesley-commave", "Cambridge to Wellesley, Just Ride", own: own, wiki: wiki))

        let red = try leg("plan-harvard-south-station", mode: .subway), wor = try leg("plan-south-station-wellesley", mode: .rail)
        rows.append(try train("Harvard to South Station, planned, no GPS", red, own: own, wiki: wiki, gps: false))
        rows.append(try train("Harvard to South Station, planned, nothing downloaded", red, own: own, wiki: [], gps: false))
        rows.append(try train("South Station to Wellesley Square, planned", wor, own: own, wiki: wiki, gps: true))
        rows.append(try train("South Station to Wellesley Square, planned, no GPS", wor, own: own, wiki: wiki, gps: false))
        // No plan. Underground: one fix walking into Harvard, then nothing.
        let harvard = red.from.coordinate, ride13 = Int(red.arrival.scheduled.timeIntervalSince(red.departure.scheduled))
        rows.append(ride("Harvard to South Station, Just Ride, no GPS", seconds: ride13, own: own, wiki: wiki) { $0 < 20 ? (harvard, 1.2, 180) : nil }.0)
        let rail = try RailLine.decode(Data(contentsOf: Self.repo.appendingPathComponent("rail/dist/rail-lines.json")))
        let n = Int(wor.arrival.scheduled.timeIntervalSince(wor.departure.scheduled))
        var pos = try XCTUnwrap(TimetablePosition(leg: wor, now: wor.departure.scheduled))
        let line = pos.line
        rows.append(ride("South Station to Wellesley Square, Just Ride", seconds: n, own: own, wiki: wiki, rail: rail) { i in
            let p = pos.position(at: wor.departure.scheduled.timeIntervalSince1970 + Double(i), fix: nil, fixAge: 999, accuracy: 0, speed: 0)
            return (line.coordinate(at: p.along), p.speed, p.along + 20 < line.length ? line.bearing(from: p.along, to: p.along + 20) : nil)
        }.0)

        print("| Ride | Min | Stories | First story (s) | Longest silence (min) |\n|---|---|---|---|---|")
        for r in rows { print("| \(r.name) | \(Int(r.minutes)) | \(r.told.count) | \(r.first.map { String(Int($0)) } ?? "never") | \(String(format: "%.1f", r.silence)) |") }
        for r in rows {
            print("- \(r.name): \(r.told.joined(separator: ", "))")
            XCTAssertGreaterThan(r.told.count, 1, "\(r.name) was silent")
            XCTAssertLessThanOrEqual(r.first ?? 999, 75, "\(r.name): first story too late")
            XCTAssertLessThanOrEqual(r.silence, 6, "\(r.name)")
        }
    }

    // MARK: Rules

    func spot(_ id: String, _ x: Double, _ y: Double, quality: Double = 0.6) -> Story {
        let c = Frame.p(x, y), l = (0..<4).map { "Sentence \($0) about \(id), which has a long and interesting past." }
        return Story(id: id, title: id, lat: c.lat, lon: c.lon, radius: 1500, category: .history, long: l, short: Array(l.prefix(2)), sources: [StorySource(title: "t", url: "u", license: "l")], quality: quality)
    }

    func testPrefersWhatIsComingUp() {
        let (r, _) = ride("ahead", seconds: 60, own: [spot("behind", 0, -1000, quality: 0.9), spot("ahead", 0, 2500, quality: 0.4)], wiki: []) { i in (Frame.p(0, Double(i) * 20), 20, 0) }
        XCTAssertEqual(r.told.first, "ahead")
    }

    func testStopsAfterTenMinutesWithoutMoving() {
        let (_, d) = ride("parked", seconds: 700, own: [], wiki: []) { i in (Frame.p(Double(i % 7) * 4, 0), 0, nil) }
        XCTAssertTrue(d.shouldStop); XCTAssertEqual(d.quiet, .parked)
        // A slow walk is still moving, and a tunnel isn't parking.
        XCTAssertFalse(ride("walk", seconds: 1500, own: [], wiki: []) { i in (Frame.p(0, Double(i) * 0.6), 0.6, 0) }.1.shouldStop)
        XCTAssertFalse(ride("tunnel", seconds: 1500, own: [], wiki: []) { i in i < 5 ? (Frame.p(0, 0), 1, 0) : nil }.1.shouldStop)
    }

    func testRepeatsOnlyAfterFourteenDaysAndOnlyWhenNothingNewIsNear() {
        var m = StoryMemory(); m.markHeard("old", at: 0)
        func told(_ day: Double, _ list: [Story]) -> [String] {
            ride("day \(day)", seconds: 60, own: list, wiki: [], memory: m, startAt: day * 86400) { i in (Frame.p(0, Double(i) * 20), 20, 0) }.0.told
        }
        XCTAssertEqual(told(13, [spot("old", 0, 2000)]), [])
        XCTAssertEqual(told(15, [spot("old", 0, 2000)]), ["old"])
        XCTAssertEqual(told(15, [spot("old", 0, 2000, quality: 1), spot("new", 0, 2500, quality: 0.1)]), ["new"])
    }

    func testCallPausesAndPicksUpAtTheSameSentence() {
        var d = RideDirector(stories: [spot("a", 0, 1000)])
        func tick(_ t: Double) -> [StoryCommand] { d.tick(RideTick(time: t, coordinate: Frame.p(0, 0), speed: 15, course: 0)) }
        _ = tick(0)
        guard case .play(let p)? = tick(10).first else { return XCTFail("no story") }
        XCTAssertEqual(p.fromSentence, 0)
        d.sentenceStarted(2, at: 20); d.interrupted(at: 25)
        guard case .play(let q)? = tick(200).first else { return XCTFail("did not pick up again") }
        XCTAssertEqual(q.story.id, "a"); XCTAssertEqual(q.fromSentence, 2)
    }

    func testChangingTheSettingWorksRightAway() {
        var d = RideDirector(stories: [spot("a", 0, 1000)])
        d.config.level = .off
        XCTAssertEqual(d.tick(RideTick(time: 0, coordinate: Frame.p(0, 0), speed: 15, course: 0)), [])
        XCTAssertEqual(d.quiet, .off)
        d.config.level = .more
        XCTAssertEqual(d.tick(RideTick(time: 30, coordinate: Frame.p(0, 0), speed: 15, course: 0)).count, 1)
        d.config.level = .off
        XCTAssertEqual(d.tick(RideTick(time: 31, coordinate: Frame.p(0, 0), speed: 15, course: 0)), [.fadeOut])
    }

    func testARouteStartedDuringJustRideKeepsTheHistory() {
        let route = StoriesTests().highwayRoute()
        let list = [spot("a", 0, 3000), spot("b", 0, 9000)]
        let (r, ride) = ride("before", seconds: 60, own: list, wiki: []) { i in (Frame.p(0, Double(i) * 20), 20, 0) }
        XCTAssertEqual(r.told, ["a"])
        var c = StoryConfig(); c.level = .more
        var d = StoryDirector(stories: list, config: c)
        d.take(ride.carry); d.joinMidTrip(at: 1000)
        let rep = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 28).fixes(), director: d)
        XCTAssertEqual(rep.played.map(\.id), ["b"]); XCTAssertEqual(rep.overlaps, [])
    }

    // MARK: Rail lines

    func testRailLineOnlyWhenTheFixesClearlyFit() throws {
        let rail = try RailLine.decode(Data(contentsOf: Self.repo.appendingPathComponent("rail/dist/rail-lines.json")))
        XCTAssertGreaterThan(rail.count, 20)
        let wor = try XCTUnwrap(rail.first { l in l.stops.contains { $0.name == "Wellesley Square" } && l.stops.contains { $0.name == "South Station" } })
        var m = RailMatcher(lines: rail), rng = SeededRNG(3)
        let from = wor.path.project(Coordinate(lat: 42.3475, lon: -71.0755))!.distanceAlong
        for a in stride(from: from, to: min(from + 6000, wor.path.length), by: 60) {
            m.add(Geo.destination(from: wor.path.coordinate(at: a), bearing: Double.random(in: 0..<360, using: &rng), distance: abs(rng.gaussian()) * 6), accuracy: 12)
        }
        XCTAssertNotNil(m.match, "a train on the Worcester line")
        for f in ["cambridge-wellesley-commave", "boston-loop", "mtcarmel-princeton"] {
            var road = RailMatcher(lines: rail); let l = try drive(f).line
            var matched = 0, n = 0
            for a in stride(from: 0, to: l.length, by: 50) { road.add(l.coordinate(at: a), accuracy: 8); n += 1; if road.match != nil { matched += 1 } }
            XCTAssertLessThan(Double(matched) / Double(n), 0.02, "\(f): a road looked like a rail line")
        }
    }

    func testTimetableCarriesTheDelayIntoTheTunnel() throws {
        let l = try leg("plan-harvard-south-station", mode: .subway), t0 = l.departure.scheduled.timeIntervalSince1970
        var on = try XCTUnwrap(TimetablePosition(leg: l, now: l.departure.scheduled)), late = on
        let mid = on.position(at: t0 + 300, fix: nil, fixAge: 99, accuracy: 0, speed: 0)
        XCTAssertGreaterThan(mid.along, 1000); XCTAssertLessThan(mid.along, on.line.length)
        // Seen at that spot two minutes later than the timetable says: still about two minutes behind afterwards.
        _ = late.position(at: t0 + 420, fix: late.line.coordinate(at: mid.along), fixAge: 1, accuracy: 10, speed: 10)
        XCTAssertEqual(late.position(at: t0 + 540, fix: nil, fixAge: 99, accuracy: 0, speed: 0).along,
                       on.position(at: t0 + 420, fix: nil, fixAge: 99, accuracy: 0, speed: 0).along, accuracy: 450)
    }

    // MARK: Wikipedia

    func testSentences() {
        XCTAssertEqual(WikiStories.sentences("The Harvard T.H. Chan School is old. St. Louis is a city in the U.S. It was founded by J. P. Morgan. Yes."),
                       ["The Harvard T.H. Chan School is old.", "St. Louis is a city in the U.S.", "It was founded by J. P. Morgan.", "Yes."])
        XCTAssertEqual(WikiStories.clean("Patoka ( pə-TOH-kə) is a town (pop. 700) in Gibson County, Indiana, United States."), "Patoka is a town in Gibson County, Indiana.")
        XCTAssertEqual(WikiStories.clean("The B&A Main Line and Smith & Sons"), "The B and A Main Line and Smith and Sons")
    }

    func page(_ title: String, _ about: String, _ text: String, cats: [String] = []) throws -> Story? {
        let j: [String: Any] = ["pageid": 1, "title": title, "description": about, "extract": text, "categories": cats.map { ["title": "Category:" + $0] }]
        return WikiStories.story(try JSONDecoder().decode(WikiPage.self, from: JSONSerialization.data(withJSONObject: j)), at: .init(lat: 40, lon: -90))
    }

    func testFilters() throws {
        let bridge = "The Old Bridge is a covered bridge over the Wabash River in Illinois. It was built in 1859 by local farmers to reach the mill. "
        let s = try XCTUnwrap(try page("Old Bridge", "Covered bridge in Illinois", bridge + "It carries 400 vehicles daily with average daily traffic falling. It was repaired in 1901."))
        XCTAssertEqual(s.category, .transport)
        // The dull sentence goes, and so does the "It" sentence that leaned on it.
        XCTAssertEqual(s.long.count, 2)
        XCTAssertTrue(s.sources[0].license.contains("CC BY-SA 4.0")); XCTAssertEqual(s.sources[0].url, "https://en.wikipedia.org/wiki/Old_Bridge")
        // Stops before a direction word or a death; never edits around it.
        XCTAssertEqual(try page("Old Bridge", "Covered bridge", bridge + "Traffic was turned away in 1950. It reopened in 1960.")?.long.count, 2)
        XCTAssertEqual(try page("Old Bridge", "Covered bridge", bridge + "Two workers were killed in 1858.")?.long.count, 2)
        XCTAssertNil(try page("Murder of Someone", "1950 murder in Illinois", bridge))
        XCTAssertNil(try page("Old Bridge", "Bridge", bridge, cats: ["Mass shootings in Illinois"]))
        XCTAssertNil(try page("John Smith", "American farmer", bridge, cats: ["Living people"]))
        XCTAssertNil(try page("List of bridges in Illinois", "", bridge))
        XCTAssertNil(try page("WRAY (AM)", "Radio station in Princeton, Indiana", bridge))
        XCTAssertNil(try page("Dullville", "Village in Illinois", "Dullville is a village in Illinois. The population was 40 at the 2020 census."))
    }

    func testEveryCollectedStoryIsFitToTell() throws {
        let all = try JSONDecoder().decode([Story].self, from: Self.data("wiki/stories.json"))
        XCTAssertGreaterThan(all.count, 300)
        for s in all {
            XCTAssertEqual(StoryText.problems(s), [], s.title)
            XCTAssertFalse(WikiStories.has(WikiStories.grim, (s.long + s.short).joined(separator: " ")), s.title)
            XCTAssertTrue(s.sources[0].url.hasPrefix("https://en.wikipedia.org/wiki/"), s.title)
        }
    }

    func testLocationIsRounded() {
        let a = WikiCell(containing: Coordinate(lat: 38.4106, lon: -87.7614)), b = WikiCell(containing: Coordinate(lat: 38.4990, lon: -87.7010))
        XCTAssertEqual(a, b, "everywhere in a square asks the same question")
        XCTAssertTrue(WikiAPI.places(a).absoluteString.contains("38.450%7C-87.750"), WikiAPI.places(a).absoluteString)
    }

    func testDecisionLogKeepsTheLastFiveChanges() {
        var l = StoryDecisionLog()
        XCTAssertTrue(l.note("a", at: 1)); XCTAssertFalse(l.note("a", at: 2))
        for (i, x) in ["b", "c", "d", "e", "f"].enumerated() { l.note(x, at: Double(3 + i)) }
        XCTAssertEqual(l.entries.map(\.text), ["f", "e", "d", "c", "b"])
    }
}
