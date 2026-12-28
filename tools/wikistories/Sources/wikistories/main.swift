// Usage: wikistories CACHE_DIR OUT.json cells 383_-877_10 ...        (cell keys: lat_lon_size in 1/100 degree)
//        wikistories CACHE_DIR OUT.json drive DRIVE_FIXTURE.json     every square a test drive crosses
//        wikistories CACHE_DIR OUT.json box minLat minLon maxLat maxLon
//        wikistories CACHE_DIR OUT_DIR library REPO MINUTES          the library: region files for Illinois, Indiana and Massachusetts
// Raw replies are cached in CACHE_DIR. One request at a time, with a pause (Wikipedia's API etiquette).
import Foundation
import NavCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

let userAgent = "CorpseGPS-stories/1.0 (+https://github.com/aidenprograms/freeman-nav)"
let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: wikistories CACHE OUT cells|drive|box ..."); exit(2) }
let cache = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

@Sendable func name(_ u: URL) -> String {   // FNV-1a: stable across runs and machines
    var h: UInt64 = 0xcbf29ce484222325
    for b in u.absoluteString.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return String(h, radix: 16) + ".json"
}

@Sendable func fetch(_ u: URL) async throws -> Data {
    let f = cache.appendingPathComponent(name(u))
    if let d = try? Data(contentsOf: f) { return d }
    var req = URLRequest(url: u); req.setValue(userAgent, forHTTPHeaderField: "User-Agent"); req.timeoutInterval = 60
    for attempt in 0..<6 {
        try await Task.sleep(nanoseconds: UInt64(attempt == 0 ? 150 : 3000 << attempt) * 1_000_000)
        let r: (Data, Int, Double?)? = await withCheckedContinuation { c in
            URLSession.shared.dataTask(with: req) { d, r, _ in
                let h = r as? HTTPURLResponse
                c.resume(returning: d.map { ($0, h?.statusCode ?? 0, h?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)) })
            }.resume()
        }
        guard let (d, code, _) = r, code == 200 else {
            if let w = r?.2 { try await Task.sleep(nanoseconds: UInt64(min(120, w)) * 1_000_000_000) }
            continue
        }
        do { _ = try WikiAPI.pages(d) } catch WikiAPI.Failure.api(let code) where code == "maxlag" { continue }
        try d.write(to: f)
        return d
    }
    throw URLError(.cannotLoadFromNetwork)
}

if args[3] == "library" {
    try await buildLibrary(repo: URL(fileURLWithPath: args[4]), out: URL(fileURLWithPath: args[2]), minutes: Double(args[5])!)
    exit(0)
}

struct Drive: Decodable { struct Step: Decodable { var coords: [[Double]] }; var steps: [Step] }
var cells: [WikiCell] = []
switch args[3] {
case "cells":
    for k in args.dropFirst(4) { let p = k.split(separator: "_").compactMap { Int($0) }; if p.count == 3 { cells.append(WikiCell(lat: p[0], lon: p[1], size: p[2])) } }
case "drive":
    for f in args.dropFirst(4) {
        let d = try JSONDecoder().decode(Drive.self, from: Data(contentsOf: URL(fileURLWithPath: f)))
        for c in WikiCell.along(Polyline(d.steps.flatMap { $0.coords.map { Coordinate(lat: $0[0], lon: $0[1]) } })) where !cells.contains(c) { cells.append(c) }
    }
case "box":
    let b = args.dropFirst(4).compactMap(Double.init)
    let a = WikiCell(containing: Coordinate(lat: b[0], lon: b[1])), z = WikiCell(containing: Coordinate(lat: b[2], lon: b[3]))
    for la in stride(from: a.lat, through: z.lat, by: 10) { for lo in stride(from: a.lon, through: z.lon, by: 10) { cells.append(WikiCell(lat: la, lon: lo, size: 10)) } }
default: exit(2)
}

var byID: [String: Story] = [:], failed: [String] = []
for (i, c) in cells.enumerated() {
    do {
        let s = try await WikiCollector.stories(in: c, fetch: fetch)
        for x in s { byID[x.id] = x }
        print("\(i + 1)/\(cells.count) \(c.key): \(s.count) stories")
    } catch { failed.append(c.key); print("\(c.key) FAILED: \(error)") }
}
let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
try e.encode(byID.values.sorted { $0.id < $1.id }).write(to: URL(fileURLWithPath: args[2]))
print("\(byID.count) stories, \(failed.count) squares failed")
exit(failed.isEmpty ? 0 : 1)
