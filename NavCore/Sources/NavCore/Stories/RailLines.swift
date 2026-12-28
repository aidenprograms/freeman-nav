import Foundation

/// Real rail line shapes bundled with the app (rail/dist/rail-lines.json, built by tools/rail/build.py).
public struct RailLine: Sendable, Identifiable {
    public struct Stop: Sendable, Equatable { public var name: String; public var coordinate: Coordinate }
    public var id: String
    public var name: String
    public var system: String
    public var kind: String
    public var path: Polyline
    public var stops: [Stop]
    var minLat = 0.0, maxLat = 0.0, minLon = 0.0, maxLon = 0.0

    public init(id: String, name: String, system: String, kind: String, path: Polyline, stops: [Stop]) {
        self.id = id; self.name = name; self.system = system; self.kind = kind; self.path = path; self.stops = stops
        minLat = (path.points.map(\.lat).min() ?? 0) - 0.003; maxLat = (path.points.map(\.lat).max() ?? 0) + 0.003
        minLon = (path.points.map(\.lon).min() ?? 0) - 0.003; maxLon = (path.points.map(\.lon).max() ?? 0) + 0.003
    }

    private struct File: Decodable {
        struct Line: Decodable {
            struct S: Decodable { var name: String; var lat: Double; var lon: Double }
            var id: String; var name: String; var system: String; var kind: String; var path: String; var stops: [S]
        }
        var lines: [Line]
    }
    public static func decode(_ data: Data) throws -> [RailLine] {
        try JSONDecoder().decode(File.self, from: data).lines.map { l in
            RailLine(id: l.id, name: l.name, system: l.system, kind: l.kind, path: Polyline(PolylineCodec.decode(l.path)),
                     stops: l.stops.map { Stop(name: $0.name, coordinate: Coordinate(lat: $0.lat, lon: $0.lon)) })
        }
    }
}

public struct RailMatch: Sendable {
    public var line: RailLine
    public var along: Double
    /// true when travelling toward the end of the path.
    public var forward: Bool
    /// Not yet passed (150 m of slack).
    public func isAhead(_ c: Coordinate) -> Bool {
        guard let p = line.path.project(c) else { return false }
        return forward ? p.distanceAlong > along - 150 : p.distanceAlong < along + 150
    }
}

/// Decides whether the fixes clearly follow a rail line. Strict on purpose: a road that only crosses or
/// runs near the tracks for a while must not match.
public struct RailMatcher: Sendable {
    public private(set) var match: RailMatch?
    private let lines: [RailLine]
    private struct Sample { var c: Coordinate; var hits: [Int: (along: Double, off: Double)] }
    private var samples: [Sample] = []
    private var misses = 0

    static let spacing = 100.0, needed = 16, tolerance = 30.0

    public init(lines: [RailLine]) { self.lines = lines }

    public mutating func add(_ c: Coordinate, accuracy: Double) {
        guard accuracy <= 50 else { return }
        if let l = samples.last, Geo.distance(l.c, c) < Self.spacing { return }
        // A long hole between fixes (a tunnel) starts the evidence over but keeps a line already matched.
        if let l = samples.last, Geo.distance(l.c, c) > 1500 { samples = [] }
        var hits: [Int: (Double, Double)] = [:]
        for (i, r) in lines.enumerated() where c.lat >= r.minLat && c.lat <= r.maxLat && c.lon >= r.minLon && c.lon <= r.maxLon {
            if let p = r.path.project(c), p.distanceFromLine < 200 { hits[i] = (p.distanceAlong, p.distanceFromLine) }
        }
        samples.append(Sample(c: c, hits: hits))
        if samples.count > Self.needed { samples.removeFirst() }

        if let m = match, let i = lines.firstIndex(where: { $0.id == m.line.id }) {
            if let h = hits[i], h.1 < 120 { match!.along = h.0; misses = 0 } else { misses += 1 }
            if misses >= 3 { match = nil; misses = 0 }
        }
        guard match == nil, samples.count == Self.needed else { return }
        var best: (Int, Double, Bool)?
        for i in Set(samples.flatMap { $0.hits.keys }) {
            let h = samples.compactMap { $0.hits[i] }
            guard h.count == samples.count, h.filter({ $0.off > Self.tolerance }).count <= 1 else { continue }
            let mean = h.reduce(0) { $0 + $1.off } / Double(h.count)
            guard mean < 15 else { continue }
            // Steady progress one way, and as far along the line as over the ground.
            let steps = zip(h, h.dropFirst()).map { $1.along - $0.along }
            let forward = steps.reduce(0, +) > 0
            guard steps.allSatisfy({ forward ? $0 > 0 : $0 < 0 }) else { continue }
            let ground = zip(samples, samples.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.c, $1.1.c) }
            guard abs(abs(steps.reduce(0, +)) - ground) < ground * 0.1 else { continue }
            if best == nil || mean < best!.1 { best = (i, mean, forward) }
        }
        if let b = best { match = RailMatch(line: lines[b.0], along: samples.last!.hits[b.0]!.along, forward: b.2) }
    }
}

/// Where a planned train is, from its timetable and live times, for tunnels with no GPS. When there are fixes they
/// win, and how early or late the train was at the last one carries into the tunnel.
public struct TimetablePosition: Sendable {
    public let line: Polyline
    private var marks: [(time: Double, along: Double)] = []
    private var late = 0.0

    public init?(leg: TransitLeg, now: Date) {
        guard leg.path.count > 1 else { return nil }
        line = Polyline(leg.path)
        guard line.length > 100 else { return nil }
        refresh(leg, now: now)
        guard marks.count >= 2 else { return nil }
    }

    /// Call when live times change.
    public mutating func refresh(_ leg: TransitLeg, now: Date) {
        marks = [(leg.departure.shown(at: now).timeIntervalSince1970, 0)]
        var at = 0.0
        for s in leg.intermediateStops {
            guard let t = s.arrival ?? s.departure, let p = line.project(s.stop.coordinate, window: at...line.length), p.distanceFromLine < 500 else { continue }
            at = max(at, p.distanceAlong)
            let a = max(marks.last!.time, t.shown(at: now).timeIntervalSince1970)
            marks.append((a, at))
            if let d = s.departure?.shown(at: now).timeIntervalSince1970, d > a { marks.append((d, at)) }
        }
        marks.append((max(marks.last!.time + 1, leg.arrival.shown(at: now).timeIntervalSince1970), line.length))
    }

    public var arrival: Double { marks.last!.time + late }

    private func scheduled(_ t: Double) -> Double {
        guard let i = marks.firstIndex(where: { $0.time > t }) else { return line.length }
        guard i > 0 else { return 0 }
        let a = marks[i - 1], b = marks[i]
        return a.along + (b.along - a.along) * (t - a.time) / max(0.001, b.time - a.time)
    }
    private func time(at along: Double) -> Double {
        guard let i = marks.firstIndex(where: { $0.along >= along && $0.along > 0 }), i > 0 else { return marks[0].time }
        let a = marks[i - 1], b = marks[i]
        return b.along - a.along < 1 ? b.time : a.time + (b.time - a.time) * (along - a.along) / (b.along - a.along)
    }

    /// Meters along the line, and speed (m/s).
    public mutating func position(at time: Double, fix: Coordinate?, fixAge: Double, accuracy: Double, speed: Double) -> (along: Double, speed: Double, estimated: Bool) {
        if let fix, fixAge <= 15, accuracy <= 100, let p = line.project(fix), p.distanceFromLine <= 200 {
            if p.distanceAlong > 200 && p.distanceAlong < line.length - 100 { late = min(1800, max(-300, time - self.time(at: p.distanceAlong))) }
            return (p.distanceAlong, max(0, speed), false)
        }
        let a = scheduled(time - late)
        return (a, max(0, (scheduled(time - late + 5) - a) / 5), true)
    }
}
