import Foundation

/// Which US state a point is in, from simplified Census outlines bundled with the app (gas/dist/us-states.json).
/// Works offline and never sends the location anywhere.
public struct StateLocator: Sendable {
    struct State: Sendable {
        var code: String
        var bbox: (minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)
        var rings: [[(Double, Double)]]   // (lon, lat)
    }
    private struct File: Decodable {
        struct S: Decodable { var code: String; var bbox: [Double]; var rings: [[[Double]]] }
        var states: [S]
    }
    let states: [State]

    /// A point this close (degrees, about 1.5 km) to a state's edge but in no state (a gap left by simplifying the
    /// outlines, or a river border) goes to the nearest state.
    static let edgeSlack = 0.015

    public init(data: Data) throws {
        let f = try JSONDecoder().decode(File.self, from: data)
        states = f.states.map { s in
            State(code: s.code, bbox: (s.bbox[0], s.bbox[1], s.bbox[2], s.bbox[3]),
                  rings: s.rings.map { $0.map { ($0[0], $0[1]) } })
        }
    }

    public func state(latitude lat: Double, longitude lon: Double) -> String? {
        for s in states where s.bbox.minLon <= lon && lon <= s.bbox.maxLon && s.bbox.minLat <= lat && lat <= s.bbox.maxLat {
            if Self.inside(lon, lat, s.rings) { return s.code }
        }
        var best: (String, Double)?
        for s in states where s.bbox.minLon - Self.edgeSlack <= lon && lon <= s.bbox.maxLon + Self.edgeSlack
            && s.bbox.minLat - Self.edgeSlack <= lat && lat <= s.bbox.maxLat + Self.edgeSlack {
            let d = Self.edgeDistance(lon, lat, s.rings)
            if d <= Self.edgeSlack, d < (best?.1 ?? .infinity) { best = (s.code, d) }
        }
        return best?.0
    }

    /// Even-odd rule over all rings (holes included).
    static func inside(_ x: Double, _ y: Double, _ rings: [[(Double, Double)]]) -> Bool {
        var c = false
        for r in rings {
            var j = r.count - 1
            for i in 0..<r.count {
                let (xi, yi) = r[i], (xj, yj) = r[j]
                if (yi > y) != (yj > y), x < (xj - xi) * (y - yi) / (yj - yi) + xi { c.toggle() }
                j = i
            }
        }
        return c
    }

    static func edgeDistance(_ x: Double, _ y: Double, _ rings: [[(Double, Double)]]) -> Double {
        var best = Double.infinity
        let k = cos(y * .pi / 180)   // degrees of longitude are shorter away from the equator
        for r in rings {
            for i in 0..<r.count {
                let (ax, ay) = r[i], (bx, by) = r[(i + 1) % r.count]
                let dx = (bx - ax) * k, dy = by - ay
                let px = (x - ax) * k, py = y - ay
                let len = dx * dx + dy * dy
                let t = len > 0 ? max(0, min(1, (px * dx + py * dy) / len)) : 0
                let ex = px - t * dx, ey = py - t * dy
                best = min(best, (ex * ex + ey * ey).squareRoot())
            }
        }
        return best
    }
}
