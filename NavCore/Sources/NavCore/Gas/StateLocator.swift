import Foundation

/// Which US state a point is in, from simplified Census outlines bundled with the app (gas/dist/us-states.bin,
/// written by tools/gas/states.py). Works offline and never sends the location anywhere.
public struct StateLocator: Sendable {
    struct State: Sendable {
        var code: String
        var bbox: (minLon: Double, minLat: Double, maxLon: Double, maxLat: Double)
        var rings: [[(Double, Double)]]   // (lon, lat)
    }
    let states: [State]

    /// A point this close (degrees, about 1.5 km) to a state's edge but in no state (a gap left by simplifying the
    /// outlines, or a river border) goes to the nearest state.
    static let edgeSlack = 0.015

    public enum LoadError: Error { case damaged }

    /// "USST", u16 version 1, u16 count; per state: 2 letters, 4 × i32 bbox, u16 rings; per ring: u32 n, n × (i32 lon, i32 lat).
    /// Coordinates are degrees × 10⁴, little endian.
    public init(data: Data) throws {
        let bytes = [UInt8](data)
        var i = 0
        func need(_ n: Int) throws { if i + n > bytes.count { throw LoadError.damaged } }
        func u16() throws -> Int { try need(2); defer { i += 2 }; return Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32() throws -> Int { try need(4); defer { i += 4 }; return Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24 }
        func deg() throws -> Double { Double(Int32(truncatingIfNeeded: UInt32(try u32()))) / 10_000 }
        try need(4)
        guard bytes[0...3].elementsEqual("USST".utf8) else { throw LoadError.damaged }
        i = 4
        guard try u16() == 1 else { throw LoadError.damaged }
        let count = try u16()
        var out: [State] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            try need(2)
            let code = String(decoding: bytes[i..<i + 2], as: UTF8.self); i += 2
            let bbox = (try deg(), try deg(), try deg(), try deg())
            var rings: [[(Double, Double)]] = []
            for _ in 0..<(try u16()) {
                let n = try u32()
                try need(n * 8)
                var r: [(Double, Double)] = []
                r.reserveCapacity(n)
                for _ in 0..<n { r.append((try deg(), try deg())) }
                rings.append(r)
            }
            out.append(State(code: code, bbox: bbox, rings: rings))
        }
        guard !out.isEmpty else { throw LoadError.damaged }
        states = out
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
