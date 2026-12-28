import Foundation
import XCTest
@testable import NavCore

/// Stories timing engine. The safety rule: a story never overlaps or delays a direction.
final class StoriesTests: XCTestCase {

    // MARK: Fixtures

    /// Straight north `length` m on a highway, exit at the end, a right turn 800 m later, arrive 600 m after.
    static func highwayRoute(length: Double = 20_000) -> NavRoute {
        let a = Frame.p(0, 0), b = Frame.p(0, length), c = Frame.p(300, length + 700), d = Frame.p(1100, length + 700)
        let e = Frame.p(1100, length + 1300)
        return NavRoute.build(stepPolylines: [[a, b], [b, c], [c, d], [d, e], [e]],
                              instructions: ["", "Take exit 5 toward Elm St", "Turn right onto Elm St", "Turn left onto Oak Ave",
                                             "The destination is on your right"],
                              expectedTravelTime: length / 30 + 200)
    }

    func story(_ id: String, at y: Double, x: Double = 150, radius: Double = 1500, sentences: Int = 5, category: StoryCategory = .history,
               quality: Double = 0.5) -> Story {
        let c = Frame.p(x, y)
        let long = (0..<sentences).map { "This is sentence \($0 + 1) of a longer story about a place called \(id) and its people." }
        return Story(id: id, title: id, lat: c.lat, lon: c.lon, radius: radius, category: category,
                     long: long, short: Array(long.prefix(2)), sources: [StorySource(title: "t", url: "u", license: "l")], quality: quality)
    }

    func director(_ stories: [Story], level: StoryLevel = .more, memory: StoryMemory = StoryMemory()) -> StoryDirector {
        var c = StoryConfig(); c.level = level
        return StoryDirector(stories: stories, memory: memory, config: c)
    }

    /// Fixes along `path` with speed changing by distance: [(fromMeters, speed)].
    func fixes(_ path: Polyline, speeds: [(Double, Double)], start: Double = 1000) -> [LocationFix] {
        var out: [LocationFix] = []
        var d = 0.0, t = start
        while d <= path.length {
            let v = speeds.last { $0.0 <= d }!.1
            let course = path.bearing(from: max(0, d - 2), to: min(path.length, d + 2))
            out.append(LocationFix(coordinate: path.coordinate(at: d), course: course, speed: v, timestamp: t))
            d += v; t += 1
        }
        out.append(LocationFix(coordinate: path.points.last!, course: nil, speed: 0, timestamp: t))
        return out
    }

    func assertSafe(_ r: StorySimulation.Report, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.overlaps, [], "a story overlapped a direction", file: file, line: line)
        XCTAssertEqual(r.interrupted, 0, "a direction had to cut a story off", file: file, line: line)
        // Stories that ran to the end finished at least 8 s before the next direction (20 s was required to start).
        let dirs = r.audio.filter { $0.kind == .direction && $0.start > r.start + 1 }
        for s in r.audio where s.kind == .story {
            if let next = dirs.first(where: { $0.start >= s.start }) {
                XCTAssertLessThanOrEqual(s.end, next.start - 7.9, "story \(s.text) ended \(next.start - s.end) s before \(next.text)", file: file, line: line)
            }
        }
    }

    // MARK: Words

    func testDirectionWordsAreRejected() {
        XCTAssertEqual(StoryText.directionWords(in: "Take the exit and merge left; the river is ahead."), ["exit", "merge", "left", "ahead"])
        XCTAssertEqual(StoryText.directionWords(in: "The turnpike opened; the town turned to coal. Civil rights."), ["turned", "rights"])
        XCTAssertEqual(StoryText.directionWords(in: "The Wright brothers left nothing here."), ["left"])
        XCTAssertEqual(StoryText.directionWords(in: "Robert Ridgway counted birds along the Wabash."), [])
        var s = story("x", at: 0); s.long[1] = "Bear right at the old mill."
        XCTAssertFalse(StoryText.problems(s).isEmpty)
        s.mode = "rail"
        XCTAssertTrue(StoryText.problems(s).isEmpty, "train stories may use the words")
    }

    // MARK: Guidance prediction (read-only)

    func testPredictionIsNeverLate() {
        for (route, speed) in [(Self.highwayRoute(), 30.0), (cityRoute(), 13.0), (Self.highwayRoute(length: 8000), 18.0)] {
            var engine = GuidanceEngine(route: route)
            _ = engine.start(at: 1000)
            var predictions: [(t: Double, at: Double)] = []
            var said: [Double] = []
            for f in DriveSimulator(path: route.polyline, speed: speed).fixes() {
                let events = engine.update(f)
                for e in events { if case .announce(let a) = e, a.kind != .system { said.append(f.timestamp) } }
                if let n = engine.storyWindow().nextDirectionIn { predictions.append((f.timestamp, f.timestamp + n)) }
            }
            XCTAssertFalse(said.isEmpty)
            for p in predictions {
                // The next direction after this moment must not come before the predicted time (1 s tick slack).
                if let next = said.first(where: { $0 > p.t }) {
                    XCTAssertGreaterThanOrEqual(p.at, p.t)
                    XCTAssertLessThanOrEqual(p.at, next + 1.01, "predicted \(p.at - p.t) s at \(p.t), direction came at \(next - p.t) s")
                }
            }
        }
    }

    func testDirectionsAreIdenticalWithStoriesOnAndOff() {
        let route = Self.highwayRoute()
        let stories = stride(from: 2000.0, to: 19000, by: 1500).map { story("s\(Int($0))", at: $0) }
        let fx = DriveSimulator(path: route.polyline, speed: 29, noiseSigma: 4).fixes()
        let off = StorySimulation().run(route: route, fixes: fx, director: nil)
        let on = StorySimulation().run(route: route, fixes: fx, director: director(stories))
        XCTAssertGreaterThan(on.storyCount, 2)
        XCTAssertEqual(off.directions.map(\.t), on.directions.map(\.t))
        XCTAssertEqual(off.directions.map(\.text), on.directions.map(\.text))
        assertSafe(on)
    }

    // MARK: Timing rules

    func testStoryStartsOnlyWhenItFinishes20sBeforeTheNextDirection() {
        let route = Self.highwayRoute()
        let stories = stride(from: 1500.0, to: 20000, by: 1000).map { story("s\(Int($0))", at: $0) }
        let r = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 30).fixes(), director: director(stories))
        assertSafe(r)
        let dirs = r.audio.filter { $0.kind == .direction && $0.start > r.start + 1 }
        for p in r.played where !p.resumed {
            if let next = dirs.first(where: { $0.start >= p.start }) {
                XCTAssertGreaterThanOrEqual(next.start - p.end, 19, "\(p.id) planned to end \(next.start - p.end) s before \(next.text)")
            }
        }
        // Nothing plays from the first exit heads-up to the end (exit, right, left within 1.5 km).
        let exitAudio = dirs.first { $0.text.contains("exit") }!.start
        XCTAssertFalse(r.audio.contains { $0.kind == .story && $0.end > exitAudio - 20 }, "\(r.audio.filter { $0.kind == .story })")
    }

    func testSpeedingUpFadesTheStoryAndItResumesAfterTheDirection() {
        // Traffic at 8 m/s; the road clears to 20 m/s just after a story starts, so the turn comes up sooner than
        // planned. The story must fade before the heads-up, then pick up at its last sentence after the turn.
        let a = Frame.p(0, 0), b = Frame.p(0, 5000), c = Frame.p(8000, 5000)
        let route = NavRoute.build(stepPolylines: [[a, b], [b, c], [c]],
                                   instructions: ["", "Turn right onto Elm St", "The destination is on your right"], expectedTravelTime: 900)
        let s = story("bridge", at: 4800, radius: 1000, sentences: 6)
        var d = director([s]); d.config.longSilence = .infinity; d.config.openRoadSpeed = 7   // let the long version start in traffic for this test
        let r = StorySimulation().run(route: route, fixes: fixes(route.polyline, speeds: [(0, 8), (3900, 20)]), director: d)
        assertSafe(r)
        XCTAssertGreaterThanOrEqual(r.faded, 1, "the story should fade when the turn came closer")
        XCTAssertTrue(r.played.contains { $0.id == "bridge" && !$0.resumed })
        XCTAssertTrue(r.played.contains { $0.id == "bridge" && $0.resumed }, "it should resume after the turn: \(r.played)")
    }

    func testNoStoriesInTheFirstAndLastMinute() {
        let route = Self.highwayRoute(length: 12_000)
        let stories = stride(from: 200.0, to: 13_000, by: 700).map { story("s\(Int($0))", at: $0, radius: 800) }
        let r = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 25).fixes(), director: director(stories))
        assertSafe(r)
        for p in r.played {
            XCTAssertGreaterThanOrEqual(p.start - r.start, 60, "\(p.id) started in the first minute")
            XCTAssertLessThanOrEqual(p.end, r.end - 59, "\(p.id) ran into the last minute")
        }
    }

    func testQuietGapsSomeAndMore() {
        let route = Self.highwayRoute(length: 40_000)
        let stories = stride(from: 1000.0, to: 39_000, by: 800).map { story("s\(Int($0))", at: $0, radius: 1000) }
        let fx = DriveSimulator(path: route.polyline, speed: 30).fixes()
        let some = StorySimulation().run(route: route, fixes: fx, director: director(stories, level: .some))
        let more = StorySimulation().run(route: route, fixes: fx, director: director(stories, level: .more))
        assertSafe(some); assertSafe(more)
        XCTAssertGreaterThan(more.storyCount, some.storyCount)
        for (rep, gap) in [(some, 180.0), (more, 60.0)] {
            let s = rep.audio.filter { $0.kind == .story }
            for (a, b) in zip(s, s.dropFirst()) { XCTAssertGreaterThanOrEqual(b.start - a.end, gap - 0.01) }
        }
        let off = StorySimulation().run(route: route, fixes: fx, director: director(stories, level: .off))
        XCTAssertEqual(off.storyCount, 0)
    }

    func testShortVersionInTownLongOnOpenRoad() {
        let route = Self.highwayRoute(length: 15_000)
        let stories = stride(from: 3000.0, to: 14_000, by: 2500).map { story("s\(Int($0))", at: $0, radius: 1500) }
        let slow = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 11).fixes(), director: director(stories))
        let fast = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 30).fixes(), director: director(stories))
        XCTAssertFalse(slow.played.isEmpty); XCTAssertFalse(fast.played.isEmpty)
        XCTAssertTrue(slow.played.allSatisfy { $0.version == .short })
        XCTAssertTrue(fast.played.contains { $0.version == .long })
        assertSafe(slow); assertSafe(fast)
    }

    func testSilentWhileOffRouteAndRerouting() {
        let route = cityRoute(elmLength: 600)
        // Long Main St so there's time for a story; the car misses the Elm St turn and keeps north.
        let main = NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 4000)], [Frame.p(0, 4000), Frame.p(600, 4000)],
                                                  [Frame.p(600, 4000), Frame.p(600, 4500)], [Frame.p(600, 4500)]],
                                  instructions: ["", "Turn right onto Elm St", "Turn left onto Oak Ave", "The destination is on your right"],
                                  expectedTravelTime: 500)
        _ = route
        let driven = Polyline([Frame.p(0, 0), Frame.p(0, 5200), Frame.p(600, 5200), Frame.p(600, 4500)])
        let stories = [story("a", at: 2000, radius: 1500, sentences: 3), story("b", at: 4700, radius: 600, sentences: 3)]
        var offTimes: [Double] = []
        let r = StorySimulation().run(route: main, fixes: DriveSimulator(path: driven, speed: 12).fixes(), director: director(stories),
                                      reroute: { c in
            offTimes.append(0)
            return NavRoute.build(stepPolylines: [[c, Frame.p(0, 5200)], [Frame.p(0, 5200), Frame.p(600, 5200)],
                                                  [Frame.p(600, 5200), Frame.p(600, 4500)], [Frame.p(600, 4500)]],
                                  instructions: ["", "Turn right onto Pine St", "Turn right onto Oak Ave", "The destination is on your left"],
                                  expectedTravelTime: 200)
        })
        XCTAssertFalse(offTimes.isEmpty, "the drive should go off route")
        assertSafe(r)
        let rerouting = r.audio.first { $0.text == "Rerouting." }!
        XCTAssertFalse(r.audio.contains { $0.kind == .story && $0.start < rerouting.end + 10 && $0.end > rerouting.start - 5 })
    }

    // MARK: Choosing

    func testFiltersByHeadingDaylightAndSeason() {
        let route = Self.highwayRoute(length: 26_000)
        var south = story("south", at: 5000); south.headings = [180]
        var seen = story("seen", at: 9000); seen.visible = true
        var winter = story("winter", at: 13_000); winter.months = [12, 1, 2]
        let plain = story("plain", at: 17_000)
        let fx = DriveSimulator(path: route.polyline, speed: 30).fixes()
        let day = StorySimulation().run(route: route, fixes: fx, director: director([south, seen, winter, plain]), daylight: true, month: 7)
        let ids = Set(day.played.map(\.id))
        XCTAssertFalse(ids.contains("south"), "heading north: a southbound-only story must not play")
        XCTAssertTrue(ids.contains("seen")); XCTAssertFalse(ids.contains("winter")); XCTAssertTrue(ids.contains("plain"))
        let night = StorySimulation().run(route: route, fixes: fx, director: director([south, seen, winter, plain]), daylight: false, month: 1)
        let nids = Set(night.played.map(\.id))
        XCTAssertFalse(nids.contains("seen"), "nothing to see at night")
        XCTAssertTrue(nids.contains("winter"))
    }

    func testOpeningAndArrivalLines() {
        let route = Self.highwayRoute(length: 10_000)
        let start = Frame.p(0, 0), end = Frame.p(1100, 11_300)
        let opening = Story(id: "open", kind: .opening, title: "o", lat: start.lat, lon: start.lon, radius: 5000, category: .places,
                            long: ["Cambridge. Old streets and new science."], short: ["Cambridge. Old streets and new science."])
        let arrival = Story(id: "arrive", kind: .arrival, title: "a", lat: end.lat, lon: end.lon, radius: 3000, category: .places,
                            long: ["Wellesley. That's the drive."], short: ["Wellesley. That's the drive."])
        let r = StorySimulation().run(route: route, fixes: DriveSimulator(path: route.polyline, speed: 28).fixes(),
                                      director: director([opening, arrival, story("mid", at: 5000)]))
        assertSafe(r)
        let o = r.played.first { $0.id == "open" }
        XCTAssertNotNil(o); XCTAssertLessThan(o!.start - r.start, 45)
        let a = r.played.first { $0.id == "arrive" }
        XCTAssertNotNil(a)
        let lastDirection = r.audio.last { $0.kind == .direction }!
        XCTAssertGreaterThanOrEqual(a!.start, lastDirection.end)
    }

    // MARK: Memory

    func testNoRepeatsUntilEverythingNearbyIsHeard() {
        let route = Self.highwayRoute(length: 12_000)
        let stories = [story("a", at: 3000, quality: 0.9), story("b", at: 3300, quality: 0.5), story("c", at: 8000, quality: 0.4)]
        let fx = DriveSimulator(path: route.polyline, speed: 30).fixes()
        var d1 = director(stories, level: .some)
        let r1 = StorySimulation().run(route: route, fixes: fx, director: d1)
        d1 = director(stories, level: .some)
        var memory = StoryMemory()
        for p in r1.played { memory.markHeard(p.id, at: p.start) }
        XCTAssertTrue(r1.played.contains { $0.id == "a" })
        let r2 = StorySimulation().run(route: route, fixes: fx.map { var f = $0; f.timestamp += 86400; return f },
                                       director: director(stories, level: .some, memory: memory))
        let first = Set(r1.played.map(\.id)), second = Set(r2.played.map(\.id))
        XCTAssertTrue(first.isDisjoint(with: second) || first.union(second).count == 3, "repeated before hearing the rest: \(first) then \(second)")
        XCTAssertFalse(second.isEmpty)
        // Never again is never played.
        var never = StoryMemory(); never.ratings["a"] = .never
        let r3 = StorySimulation().run(route: route, fixes: fx, director: director(stories, memory: never))
        XCTAssertFalse(r3.played.contains { $0.id == "a" })
    }

    func testFrequentRoadSavesStoriesForLater() {
        let route = Self.highwayRoute(length: 30_000)
        let stories = stride(from: 2000.0, to: 29_000, by: 1500).map { story("s\(Int($0))", at: $0, radius: 800) }
        var memory = StoryMemory()
        let cells = StoryMemory.signature(of: route.polyline)
        for i in 0..<3 { memory.recordTrip(cells: cells, heard: [], at: 1000 - Double(i) * 86400) }
        let fx = DriveSimulator(path: route.polyline, speed: 30).fixes()
        let fresh = StorySimulation().run(route: route, fixes: fx, director: director(stories))
        let often = StorySimulation().run(route: route, fixes: fx, director: director(stories, memory: memory))
        let budget = Int((Double(stories.count) / 4).rounded(.up))
        XCTAssertGreaterThan(fresh.storyCount, budget)
        // After the trip's share of new ones they come at least five minutes apart, but never stop.
        XCTAssertLessThan(often.storyCount, fresh.storyCount)
        let told = often.audio.filter { $0.kind == .story }.dropFirst(budget - 1)
        for (a, b) in zip(told, told.dropFirst()) { XCTAssertGreaterThanOrEqual(b.start - a.end, 299) }
        XCTAssertGreaterThan(often.storyCount, 0)
    }

    func testLinkingSentenceOnlyRightAfterTheLinkedStory() {
        let route = Self.highwayRoute(length: 16_000)
        let a = story("coal", at: 3000, category: .industry, quality: 0.9)
        var b = story("rail", at: 6000, category: .transport, quality: 0.8)
        b.links = ["coal": "The coal had to go somewhere."]
        let fx = DriveSimulator(path: route.polyline, speed: 30).fixes()
        var linked: StoryPlayback?
        var d = director([a, b])
        let r = StorySimulation().run(route: route, fixes: fx, director: d)
        XCTAssertEqual(r.played.map(\.id).prefix(2), ["coal", "rail"])
        // Check the connector directly with the director.
        d = director([b])
        d.setRoute(route.polyline, destination: nil, at: 0)
        for f in fx {
            let tick = StoryTick(time: f.timestamp, along: route.polyline.project(f.coordinate, window: 0...route.length, course: nil)!.distanceAlong,
                                 speed: 30, course: 0, window: StoryGuidanceWindow(nextDirectionIn: 500, nextManeuverIn: 600, nextManeuverComplex: false, upcomingStep: 1, isOffRoute: false),
                                 remainingTime: 400)
            for c in d.tick(tick) { if case .play(let p) = c { linked = p } }
            if linked != nil { break }
        }
        XCTAssertEqual(linked?.story.id, "rail")
        XCTAssertNil(linked?.connector, "no link without hearing the coal story first")
    }

    func testTrainModeHasNoDirectionRules() {
        let line = Polyline([Frame.p(0, 0), Frame.p(0, 30_000)])
        var s = story("platform", at: 10_000, radius: 3000); s.mode = "rail"; s.long[0] = "The line turns west at the old junction."
        var c = StoryConfig(); c.level = .more; c.mode = "rail"
        var d = StoryDirector(stories: [s], config: c)
        d.setRoute(line, destination: nil, at: 0)
        var played = false
        for t in stride(from: 0.0, to: 900, by: 1) {
            let tick = StoryTick(time: t, along: t * 30, speed: 30, course: 0,
                                 window: StoryGuidanceWindow(nextDirectionIn: nil, nextManeuverIn: nil, nextManeuverComplex: false, upcomingStep: 0, isOffRoute: false),
                                 remainingTime: 1000 - t)
            for cmd in d.tick(tick) { if case .play = cmd { played = true } }
        }
        XCTAssertTrue(played)
    }

    func testSunElevation() {
        let boston = Coordinate(lat: 42.36, lon: -71.06)
        // 2026-06-21 16:45 UTC is about solar noon in Boston; 04:45 UTC is the middle of the night.
        XCTAssertGreaterThan(Sun.elevation(at: Date(timeIntervalSince1970: 1782060300), boston), 65)
        XCTAssertLessThan(Sun.elevation(at: Date(timeIntervalSince1970: 1782017100), boston), -15)
        XCTAssertFalse(Sun.isDaylight(at: Date(timeIntervalSince1970: 1782017100), boston))
    }
}
