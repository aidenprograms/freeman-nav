import Foundation
import NavCore

/// One tile of the library: a region file of its own, small enough to download for a trip.
struct Tile: Hashable {
    var lat: Int, lon: Int, size: Int      // hundredths of a degree, south-west corner
    var id: String { "lib-\(lat)_\(lon)_\(size)".replacingOccurrences(of: "_-", with: "_w") }
    var cells: [WikiCell] {
        stride(from: lat, to: lat + size, by: 10).flatMap { la in stride(from: lon, to: lon + size, by: 10).map { WikiCell(lat: la, lon: $0, size: 10) } }
    }
    var center: Coordinate { Coordinate(lat: Double(lat) / 100 + Double(size) / 200, lon: Double(lon) / 100 + Double(size) / 200) }
    var bbox: [Double] { [Double(lat) / 100, Double(lon) / 100, Double(lat + size) / 100, Double(lon + size) / 100] }
    func contains(_ c: Coordinate) -> Bool { c.lat >= bbox[0] && c.lat < bbox[2] && c.lon >= bbox[1] && c.lon < bbox[3] }
}

let states: Set<String> = ["IL", "IN", "MA"]
/// Most stories kept per tile, best first, so one download stays reasonable.
let tileLimit = 160

struct LibraryFile: Encodable {
    var v = 1, region: String, name: String, built: String, rank: Int, bbox: [Double]
    var license = "Story text from Wikipedia, CC BY-SA 4.0, shortened; the article is credited on each story."
    var stories: [Story]
}

func buildLibrary(repo: URL, out: URL, minutes: Double) async throws {
    let states_ = try StateLocator(data: Data(contentsOf: repo.appendingPathComponent("gas/dist/us-states.bin")))
    let rails = try RailLine.decode(Data(contentsOf: repo.appendingPathComponent("rail/dist/rail-lines.json")))
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

    // Half-degree tiles, fifths of a degree around Boston and Chicago.
    var tiles: [Tile] = []
    for la in stride(from: 3650, to: 4300, by: 50) {
        for lo in stride(from: -9200, to: -6950, by: 50) {
            let dense = (la >= 4200 && lo >= -7150 && lo < -7050) || ((4150..<4250).contains(la) && (-8850 ..< -8750).contains(lo))
            guard !dense else { continue }
            tiles.append(Tile(lat: la, lon: lo, size: 50))
        }
    }
    for (la0, lo0) in [(4200, -7150), (4150, -8850)] {
        for la in stride(from: la0, to: la0 + 100, by: 20) { for lo in stride(from: lo0, to: lo0 + 100, by: 20) { tiles.append(Tile(lat: la, lon: lo, size: 20)) } }
    }
    func inStates(_ c: WikiCell) -> Bool { states_.state(latitude: c.center.lat, longitude: c.center.lon).map(states.contains) ?? false }
    tiles = tiles.filter { $0.cells.contains(where: inStates) }

    // Mount Carmel, Princeton and Evansville; Boston, Cambridge and Wellesley; the train lines; then the rest.
    let home = [(38.41, -87.76), (38.36, -87.57), (37.97, -87.56)], boston = [(42.36, -71.06), (42.37, -71.11), (42.30, -71.29)]
    let amtrak = [(39.12, -88.54), (39.48, -88.37), (39.68, -88.31), (40.12, -88.24), (40.46, -88.10), (40.78, -87.99), (41.12, -87.86), (41.55, -87.67), (41.88, -87.64)]
    func holds(_ t: Tile, _ l: [(Double, Double)]) -> Bool { l.contains { t.contains(Coordinate(lat: $0.0, lon: $0.1)) } }
    func rank(_ t: Tile) -> Int {
        if holds(t, home) { return 1 }
        if holds(t, boston) { return 2 }
        if holds(t, amtrak) || rails.contains(where: { $0.path.points.contains(where: t.contains) }) { return 3 }
        return 4
    }
    let ranked = tiles.map { ($0, rank($0)) }.sorted { ($0.1, Geo.distance($0.0.center, Coordinate(lat: 38.41, lon: -87.76))) < ($1.1, Geo.distance($1.0.center, Coordinate(lat: 38.41, lon: -87.76))) }

    var own: [Story] = []
    for f in try FileManager.default.contentsOfDirectory(at: repo.appendingPathComponent("stories/dist"), includingPropertiesForKeys: nil) where f.pathExtension == "json" {
        if let r = try? JSONDecoder().decode(StoryRegionFile.self, from: Data(contentsOf: f)) { own += r.stories }
    }
    let covered = WikiStories.covered(by: own)

    // Tiles with no file first, in order; then the oldest, to pick up changes in the articles.
    func age(_ t: Tile) -> String {
        struct Head: Decodable { var built: String }
        return (try? JSONDecoder().decode(Head.self, from: Data(contentsOf: out.appendingPathComponent(t.id + ".json"))))?.built ?? ""
    }
    let ages = Dictionary(uniqueKeysWithValues: ranked.map { ($0.0, age($0.0)) })
    let todo = ranked.filter { ages[$0.0] == "" } + ranked.filter { ages[$0.0] != "" }.sorted { ages[$0.0]! < ages[$1.0]! }
    print("\(ranked.count) tiles, \(ranked.filter { ages[$0.0] == "" }.count) not built yet")
    let start = Date(), stamp = ISO8601DateFormatter()
    for (t, r) in todo {
        if Date().timeIntervalSince(start) > minutes * 60 { print("time is up; the next run goes on from here"); break }
        // Refresh a tile only once a month.
        if let d = stamp.date(from: ages[t]!), Date().timeIntervalSince(d) < 30 * 86400 { continue }
        var found: [String: Story] = [:], ok = true
        for c in t.cells where inStates(c) || r <= 3 {
            do { for s in try await WikiCollector.stories(in: c, skipping: covered, fetch: fetch) where t.contains(s.coordinate) || !tiles.contains(where: { $0 != t && $0.contains(s.coordinate) }) { found[s.id] = s } }
            catch { ok = false; print("\(t.id): square \(c.key) failed: \(error)") }
        }
        guard ok else { continue }       // never publish half a tile; the replies so far are cached for the next run
        // Bare building descriptions only where there's little else.
        let good = found.values.filter { $0.quality >= 0.3 }
        let best = (good.count >= 60 ? good : Array(found.values)).sorted { ($0.quality, $1.id) > ($1.quality, $0.id) }.prefix(tileLimit).sorted { $0.id < $1.id }
        for s in best { precondition(StoryText.problems(s).isEmpty && s.isWikipedia && !s.sources.isEmpty) }
        let file = LibraryFile(region: t.id, name: "Wikipedia library", built: stamp.string(from: Date()), rank: r, bbox: t.bbox, stories: Array(best))
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try e.encode(file).write(to: out.appendingPathComponent(t.id + ".json"))
        print("\(t.id) (group \(r)): \(best.count) stories of \(found.count), \(Int(Date().timeIntervalSince(start))) s")
    }
}
