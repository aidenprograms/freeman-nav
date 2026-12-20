import Foundation
@testable import NavCore

/// Local test frame: x meters east, y meters north of a fixed origin in Cambridge, MA.
enum Frame {
    static let origin = Coordinate(lat: 42.3736, lon: -71.1190)
    static func p(_ x: Double, _ y: Double) -> Coordinate {
        let north = Geo.destination(from: origin, bearing: 0, distance: abs(y))
        let n = y >= 0 ? north : Geo.destination(from: origin, bearing: 180, distance: abs(y))
        return Geo.destination(from: n, bearing: x >= 0 ? 90 : 270, distance: abs(x))
    }
}

/// Deterministic RNG so noisy drives are reproducible.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func gaussian() -> Double {
        let u1 = max(Double.random(in: 0..<1, using: &self), 1e-12), u2 = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Simulates a drive along `path` and records fixes once per `interval` seconds.
struct DriveSimulator {
    var path: Polyline
    var speed: Double                 // m/s
    var interval = 1.0
    var noiseSigma = 0.0              // meters
    var gap: ClosedRange<Double>?     // distance range with no fixes (tunnel)
    var seed: UInt64 = 7
    var startTime = 1000.0

    func fixes() -> [LocationFix] {
        var rng = SeededRNG(seed)
        var out: [LocationFix] = []
        var d = 0.0, t = startTime
        while d <= path.length {
            if !(gap?.contains(d) ?? false) {
                var c = path.coordinate(at: d)
                if noiseSigma > 0 {
                    c = Geo.destination(from: c, bearing: Double.random(in: 0..<360, using: &rng), distance: abs(rng.gaussian() * noiseSigma))
                }
                let course = path.bearing(from: max(0, d - 2), to: min(path.length, d + 2))
                out.append(LocationFix(coordinate: c, course: course, speed: speed,
                                       horizontalAccuracy: noiseSigma > 0 ? noiseSigma * 2 : 5, timestamp: t))
            }
            d += speed * interval; t += interval
        }
        // Final fix exactly at the end.
        out.append(LocationFix(coordinate: path.points.last!, course: nil, speed: 0, horizontalAccuracy: 5, timestamp: t))
        return out
    }
}

struct DriveLog {
    var events: [(t: Double, along: Double, event: GuidanceEvent)] = []
    var announcements: [Announcement] { events.compactMap { if case .announce(let a) = $0.event { return a } else { return nil } } }
    var maneuverAnnouncements: [Announcement] { announcements.filter { $0.kind != .system } }
    var offRouteCount: Int { events.filter { $0.event == .offRoute }.count }
    var arrived: Bool { events.contains { $0.event == .arrived } }
}

func drive(_ engine: inout GuidanceEngine, _ fixes: [LocationFix]) -> DriveLog {
    var log = DriveLog()
    for e in engine.start(at: fixes.first?.timestamp ?? 0) { log.events.append((0, 0, e)) }
    for f in fixes {
        for e in engine.update(f) { log.events.append((f.timestamp, engine.state.distanceAlong, e)) }
    }
    return log
}

/// The standard city test route:
///   start (0,0) north 800 m on Main St -> right onto Elm St east `elmLength` m -> left onto Oak Ave
///   north 500 m -> destination on the right.
func cityRoute(elmLength: Double = 600) -> NavRoute {
    let a = Frame.p(0, 0), b = Frame.p(0, 800), c = Frame.p(elmLength, 800), d = Frame.p(elmLength, 1300)
    return NavRoute.build(
        stepPolylines: [[a, b], [b, c], [c, d], [d]],
        instructions: ["", "Turn right onto Elm St", "Turn left onto Oak Ave", "The destination is on your right"],
        expectedTravelTime: 180)
}
