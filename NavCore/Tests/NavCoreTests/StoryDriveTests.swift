import XCTest
@testable import NavCore

/// Phase 7: Stories on real road geometry (OpenStreetMap, via OSRM; Fixtures/drives) with the published
/// stories. Every drive runs twice, Stories off and on: direction times and words must be identical, and no
/// story sound may overlap a direction. Writes a report (STORY_REPORT=path, default the temp folder).
final class StoryDriveTests: XCTestCase {
    struct Drive: Decodable {
        struct Step: Decodable { var text: String; var coords: [[Double]] }
        var name: String; var seconds: Double; var meters: Double; var steps: [Step]
    }

    struct Scenario {
        var name: String
        var drive: String
        var speedFactor = 1.0
        var daylight = true
        var month = 6
        var jam: ClosedRange<Double>? = nil        // fraction of the route crawled at 2 m/s
        var gap: ClosedRange<Double>? = nil        // fraction with no GPS fixes
        var detour: Double? = nil                  // fraction where the car leaves the route for a while
        var noInternet = false                     // only the stories bundled with the app
        var turnedOnAfter: Double? = nil           // Stories switched on this many seconds into the drive
        var level: StoryLevel = .more
    }

    private static let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    private func load(_ name: String) throws -> NavRoute {
        let url = Self.here.appendingPathComponent("Fixtures/drives/\(name).json")
        let d = try JSONDecoder().decode(Drive.self, from: Data(contentsOf: url))
        return NavRoute.build(stepPolylines: d.steps.map { $0.coords.map { Coordinate(lat: $0[0], lon: $0[1]) } },
                              instructions: d.steps.map(\.text), expectedTravelTime: d.seconds)
    }

    private func stories() throws -> [Story] {
        let dist = Self.here.appendingPathComponent("../../../stories/dist").standardized
        let m = try JSONDecoder().decode(StoryManifest.self, from: Data(contentsOf: dist.appendingPathComponent("manifest.json")))
        return try m.regions.flatMap { try JSONDecoder().decode(StoryRegionFile.self, from: Data(contentsOf: dist.appendingPathComponent("\($0.id).json"))).stories }
    }

    /// Fixes along the route with this scenario's speeds, GPS gap and detour.
    private func fixes(_ route: NavRoute, _ s: Scenario) -> [LocationFix] {
        let line = route.polyline, L = line.length
        let base = L / max(60, route.expectedTravelTime) * s.speedFactor
        var out: [LocationFix] = []
        var d = 0.0, t = 1_000_000.0
        while d < L {
            let f = d / L
            var v = base
            if let j = s.jam, j.contains(f) { v = 2 }
            if d < 300 { v = min(v, 8) }                  // pulling out
            if L - d < 400 { v = min(v, 7) }             // arriving
            var c = line.coordinate(at: d)
            var course: Double? = line.bearing(from: max(0, d - 2), to: min(L, d + 2))
            if let x = s.detour, f >= x, f < x + 0.02 {
                // Off the route: 120 m to the side of it, still moving.
                c = Geo.destination(from: c, bearing: (course ?? 0) + 90, distance: 120)
                course = nil
            }
            if !(s.gap?.contains(f) ?? false) {
                out.append(LocationFix(coordinate: c, course: course, speed: v, horizontalAccuracy: 8, timestamp: t))
            }
            d += v; t += 1
        }
        out.append(LocationFix(coordinate: line.points.last!, course: nil, speed: 0, horizontalAccuracy: 5, timestamp: t))
        out.append(LocationFix(coordinate: line.points.last!, course: nil, speed: 0, horizontalAccuracy: 5, timestamp: t + 60))
        return out
    }

    static func remainder(of route: NavRoute, from c: Coordinate) -> NavRoute? {
        guard let p = route.polyline.project(c) else { return nil }
        let pts = route.polyline.points
        let line = Polyline([c, p.point] + pts[(p.segmentIndex + 1)...])
        let shift = p.distanceAlong - Geo.distance(c, p.point)
        var steps = [RouteStep(maneuver: Maneuver(kind: .depart), instructionText: "Head out", maneuverDistance: 0)]
        steps += route.steps.filter { $0.maneuverDistance > p.distanceAlong + 1 }.map {
            var s = $0; s.maneuverDistance = min(line.length, $0.maneuverDistance - shift); return s
        }
        let frac = line.length / max(1, route.polyline.length)
        return NavRoute(polyline: line, steps: steps, expectedTravelTime: route.expectedTravelTime * frac)
    }

    struct Row { var name: String; var minutes: Double; var stories: Int; var ids: [String]; var longestSilence: Double
                 var faded: Int; var interrupted: Int; var overlaps: [String]; var odd: [String]; var directions: Int }

    private func run(_ s: Scenario, all: [Story]) throws -> Row {
        let route = try load(s.drive)
        let f = fixes(route, s)
        var sim = StorySimulation()
        sim.estimator = DefaultDurationEstimator()
        // A reroute starts where the car is, like Apple's: the rest of the same roads from the nearest point.
        let reroute: (Coordinate) -> NavRoute? = { c in Self.remainder(of: route, from: c) }
        let off = sim.run(route: route, fixes: f, director: nil, daylight: s.daylight, month: s.month, reroute: reroute)
        var config = StoryConfig(); config.level = s.level
        let director = StoryDirector(stories: s.noInternet ? all.filter { !$0.isWikipedia } : all, config: config)
        let on = sim.run(route: route, fixes: f, director: director, daylight: s.daylight, month: s.month, turnedOnAfter: s.turnedOnAfter, reroute: reroute)

        // Directions identical, word for word and second for second.
        XCTAssertEqual(off.directions.count, on.directions.count, s.name)
        for (a, b) in zip(off.directions, on.directions) {
            XCTAssertEqual(a.t, b.t, accuracy: 1e-9, s.name); XCTAssertEqual(a.text, b.text, s.name)
        }
        XCTAssertEqual(on.overlaps, [], s.name)
        // Leaving the route can't be predicted: "Rerouting" stops a story at once (still no overlap).
        XCTAssertLessThanOrEqual(on.interrupted, s.detour == nil ? 0 : 1, "\(s.name): a story was cut off by a direction nobody predicted")

        // Out of place: told far from its spot, a "you can see it" story at night, or out of season.
        var odd: [String] = []
        for p in on.played where !p.resumed {
            guard let st = all.first(where: { $0.id == p.id }), st.kind == .story else { continue }
            if let fx = f.min(by: { abs($0.timestamp - p.start) < abs($1.timestamp - p.start) }) {
                let km = Geo.distance(fx.coordinate, st.coordinate) / 1000
                if km * 1000 > st.radius * 1.5 { odd.append("\(p.id) started \(String(format: "%.1f", km)) km away (radius \(Int(st.radius)) m)") }
            }
            if st.visible && !s.daylight { odd.append("\(p.id) says you can see it, at night") }
            if let m = st.months, !m.contains(s.month) { odd.append("\(p.id) out of season") }
        }
        XCTAssertTrue(odd.filter { $0.contains("night") || $0.contains("season") }.isEmpty, "\(s.name): \(odd)")
        if ProcessInfo.processInfo.environment["STORY_WHY"] != nil { print("WHY \(s.name)", on.quietTime.map { "\($0.key.rawValue) \(Int($0.value))s" }.sorted()) }
        return Row(name: s.name, minutes: (on.end - on.start) / 60, stories: on.storyCount,
                   ids: on.played.filter { !$0.resumed }.map { "\($0.id) (\($0.version.rawValue))" },
                   longestSilence: on.longestSilence, faded: on.faded, interrupted: on.interrupted, overlaps: on.overlaps,
                   odd: odd, directions: on.directions.count)
    }

    static let scenarios: [Scenario] = {
        var list: [Scenario] = []
        for d in ["cambridge-wellesley-pike", "cambridge-wellesley-commave", "boston-loop", "mtcarmel-princeton", "mtcarmel-evansville"] {
            for back in [false, true] {
                let name = back ? d + "-back" : d
                list.append(Scenario(name: "\(name), day", drive: name))
                list.append(Scenario(name: "\(name), night", drive: name, daylight: false, month: 12))
            }
        }
        list += [
            Scenario(name: "highway: Boston to Worcester on the Pike", drive: "boston-worcester-pike"),
            Scenario(name: "highway, fast (30% over)", drive: "boston-worcester-pike-back", speedFactor: 1.3),
            Scenario(name: "city: Evansville", drive: "evansville-city"),
            Scenario(name: "traffic jam: Cambridge to Wellesley", drive: "cambridge-wellesley-commave", jam: 0.3...0.5),
            Scenario(name: "missed turn and reroute: Boston loop", drive: "boston-loop", detour: 0.4),
            Scenario(name: "lost GPS: Mount Carmel to Evansville by Route 1", drive: "mtcarmel-evansville-il1", gap: 0.45...0.55),
            Scenario(name: "no internet: bundled stories only", drive: "mtcarmel-evansville-il1-back", noInternet: true),
            Scenario(name: "rural Illinois outside our regions", drive: "rural-illinois"),
            Scenario(name: "rural Illinois, back", drive: "rural-illinois-back"),
            Scenario(name: "Stories turned on 10 minutes in: Mount Carmel to Evansville", drive: "mtcarmel-evansville", turnedOnAfter: 600),
            Scenario(name: "Some (3 minute gaps): Cambridge to Wellesley", drive: "cambridge-wellesley-pike", level: .some),
        ]
        return list
    }()

    func testTwentyPlusDrives() throws {
        let all = try stories() + RideTests.wiki()
        var rows: [Row] = []
        for s in Self.scenarios { rows.append(try run(s, all: all)) }
        XCTAssertGreaterThanOrEqual(rows.count, 20)
        for r in rows where r.minutes > 15 { XCTAssertGreaterThan(r.stories, 1, "\(r.name) was silent") }

        var md = "# Stories: simulated drives\n\nReal road geometry (OpenStreetMap via OSRM), the published stories, Stories on More unless noted. "
        md += "Each drive ran with Stories off and on; direction times and words were identical in every one.\n\n"
        md += "| Drive | Min | Directions | Stories | Longest silence (min) | Faded early | Cut off | Overlaps |\n|---|---|---|---|---|---|---|---|\n"
        for r in rows {
            md += "| \(r.name) | \(Int(r.minutes.rounded())) | \(r.directions) | \(r.stories) | \(String(format: "%.1f", r.longestSilence)) | \(r.faded) | \(r.interrupted) | \(r.overlaps.count) |\n"
        }
        md += "\n## What played\n\n"
        for r in rows {
            md += "- **\(r.name)**: \(r.ids.isEmpty ? "nothing" : r.ids.joined(separator: ", "))\n"
            for o in r.odd { md += "  - out of place: \(o)\n" }
        }
        // Battery: the extra work Stories add per location fix (once a second while driving).
        let route = try load("mtcarmel-evansville-il1")
        let f = fixes(route, Scenario(name: "cost", drive: ""))
        var sim = StorySimulation(); sim.estimator = DefaultDurationEstimator()
        var cfg = StoryConfig(); cfg.level = .more
        let t0 = Date(); _ = sim.run(route: route, fixes: f, director: nil)
        let t1 = Date(); _ = sim.run(route: route, fixes: f, director: StoryDirector(stories: all, config: cfg))
        let t2 = Date()
        let perFix = max(0, (t2.timeIntervalSince(t1) - t1.timeIntervalSince(t0))) / Double(f.count) * 1000
        let bytes = try FileManager.default.contentsOfDirectory(atPath: Self.here.appendingPathComponent("../../../stories/dist").standardized.path)
            .filter { $0.hasSuffix(".json") }
            .reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: Self.here.appendingPathComponent("../../../stories/dist/\($1)").standardized.path)[.size] as? Int) ?? 0) }
        md += "\n## Battery and data\n\n- Stories add \(String(format: "%.3f", perFix)) ms of work per location fix (one a second), measured on this machine over an 80-minute drive with all \(all.count) stories loaded. No timers, no network while driving.\n"
        md += "- Data: all eight story areas together are \(bytes / 1024) KB; a trip downloads only the areas it passes through, once, then they work offline. Nothing is sent: the route never leaves the phone.\n"
        XCTAssertLessThan(perFix, 5, "Stories cost too much per fix")
        let path = ProcessInfo.processInfo.environment["STORY_REPORT"] ?? NSTemporaryDirectory() + "story-drives.md"
        try md.write(toFile: path, atomically: true, encoding: .utf8)
        print(md)
    }
}
