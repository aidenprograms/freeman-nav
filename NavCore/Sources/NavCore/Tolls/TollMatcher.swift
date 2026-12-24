import Foundation

/// Finds the tolls a route actually pays: the route must pass within `radius` of a toll point while travelling in
/// the charged direction. A road crossed over or under meets the point at an angle and doesn't count; a frontage
/// road runs beside it, farther than `radius`. Several gantries or lanes of one toll count once.
public struct TollMatcher: Sendable {
    public let data: TollData
    public var radius: Double = 25
    /// Two passes of the same toll closer than this along the route are one toll (lanes, gantry pairs).
    public var sameTollWithin: Double = 2_000
    private let grid: [Int64: [Int]]

    public init(data: TollData) {
        self.data = data
        var g: [Int64: [Int]] = [:]
        for (i, p) in data.points.enumerated() { g[Self.cell(p.lat, p.lon), default: []].append(i) }
        self.grid = g
    }

    public struct Passage: Sendable, Equatable {
        public var point: TollPoint
        /// Meters from the start of the route.
        public var distanceAlong: Double
    }

    private static func cell(_ lat: Double, _ lon: Double) -> Int64 {
        Int64((lat * 100).rounded(.down)) * 100_000 + Int64((lon * 100).rounded(.down))
    }

    /// Tolls passed along `route`, in order.
    public func passages(along route: Polyline) -> [Passage] {
        guard !route.isEmpty else { return [] }
        let pad = 0.0005   // ~50 m in degrees, more than `radius`
        var hits: [(Int, Double)] = []
        for s in 0..<(route.points.count - 1) {
            let a = route.points[s], b = route.points[s + 1]
            let segBearing = Geo.bearing(a, b)
            let lat0 = min(a.lat, b.lat) - pad, lat1 = max(a.lat, b.lat) + pad
            let lon0 = min(a.lon, b.lon) - pad, lon1 = max(a.lon, b.lon) + pad
            var la = (lat0 * 100).rounded(.down)
            while la <= (lat1 * 100).rounded(.down) {
                var lo = (lon0 * 100).rounded(.down)
                while lo <= (lon1 * 100).rounded(.down) {
                    for i in grid[Int64(la) * 100_000 + Int64(lo)] ?? [] {
                        let p = data.points[i]
                        let proj = Geo.project(p.coordinate, ontoSegment: a, b)
                        guard proj.distance <= (p.radius ?? radius),
                              abs(Geo.angleDiff(from: segBearing, to: p.bearing)) <= p.tolerance
                                || (p.bothWays == true && abs(Geo.angleDiff(from: segBearing, to: p.bearing + 180)) <= p.tolerance) else { continue }
                        hits.append((i, route.cumulative[s] + Geo.distance(a, proj.point)))
                    }
                    lo += 1
                }
                la += 1
            }
        }
        hits.sort { $0.1 < $1.1 }
        var out: [Passage] = []
        var lastSeen: [String: Double] = [:]
        for (i, d) in hits {
            let p = data.points[i]
            if let prev = lastSeen[p.group], d - prev < sameTollWithin { lastSeen[p.group] = d; continue }
            lastSeen[p.group] = d
            out.append(Passage(point: p, distanceAlong: d))
        }
        return out
    }
}
