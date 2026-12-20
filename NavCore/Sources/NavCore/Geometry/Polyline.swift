import Foundation

/// An ordered list of coordinates with precomputed cumulative distances.
public struct Polyline: Sendable, Equatable {
    public let points: [Coordinate]
    /// cumulative[i] = meters from points[0] to points[i]
    public let cumulative: [Double]

    public init(_ points: [Coordinate]) {
        // Drop consecutive duplicates; they break bearings.
        var cleaned: [Coordinate] = []
        cleaned.reserveCapacity(points.count)
        for p in points where cleaned.last.map({ Geo.distance($0, p) > 0.01 }) ?? true {
            cleaned.append(p)
        }
        self.points = cleaned
        var c = [Double](repeating: 0, count: cleaned.count)
        for i in cleaned.indices.dropFirst() {
            c[i] = c[i - 1] + Geo.distance(cleaned[i - 1], cleaned[i])
        }
        self.cumulative = c
    }

    public var length: Double { cumulative.last ?? 0 }
    public var isEmpty: Bool { points.count < 2 }

    public struct Projection: Sendable, Equatable {
        public var point: Coordinate
        public var distanceAlong: Double
        public var distanceFromLine: Double
        public var segmentIndex: Int
        public var segmentBearing: Double
    }

    /// Bearing of the segment that starts at index i.
    public func segmentBearing(_ i: Int) -> Double {
        guard i + 1 < points.count else { return i > 0 ? Geo.bearing(points[i - 1], points[i]) : 0 }
        return Geo.bearing(points[i], points[i + 1])
    }

    /// Projects `p` onto the polyline. If `window` is given, only segments overlapping that
    /// distance range are considered (keeps the snap from jumping to a part of the route that
    /// doubles back nearby). If `course` is valid, segments whose bearing differs from it by
    /// more than 90° are penalised so the snap prefers the direction of travel.
    public func project(_ p: Coordinate, window: ClosedRange<Double>? = nil, course: Double? = nil) -> Projection? {
        guard points.count >= 2 else { return nil }
        var best: (score: Double, proj: Projection)?
        for i in 0..<(points.count - 1) {
            if let w = window, cumulative[i + 1] < w.lowerBound || cumulative[i] > w.upperBound { continue }
            let r = Geo.project(p, ontoSegment: points[i], points[i + 1])
            let bearing = segmentBearing(i)
            var score = r.distance
            if let c = course, abs(Geo.angleDiff(from: bearing, to: c)) > 90 { score += 40 }
            if best == nil || score < best!.score {
                let along = cumulative[i] + r.t * (cumulative[i + 1] - cumulative[i])
                best = (score, Projection(point: r.point, distanceAlong: along, distanceFromLine: r.distance,
                                          segmentIndex: i, segmentBearing: bearing))
            }
        }
        return best?.proj
    }

    /// The coordinate `d` meters along the line (clamped).
    public func coordinate(at d: Double) -> Coordinate {
        guard let first = points.first else { return Coordinate(lat: 0, lon: 0) }
        if d <= 0 || points.count == 1 { return first }
        if d >= length { return points[points.count - 1] }
        let i = segmentIndex(at: d)
        let segLen = cumulative[i + 1] - cumulative[i]
        let t = segLen > 0 ? (d - cumulative[i]) / segLen : 0
        let a = points[i], b = points[i + 1]
        return Coordinate(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    }

    /// Index of the segment containing distance d.
    public func segmentIndex(at d: Double) -> Int {
        var lo = 0, hi = points.count - 2
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cumulative[mid] <= d { lo = mid } else { hi = mid - 1 }
        }
        return max(0, lo)
    }

    /// Average bearing of the stretch [d1, d2] (uses endpoints of that stretch).
    public func bearing(from d1: Double, to d2: Double) -> Double {
        Geo.bearing(coordinate(at: d1), coordinate(at: d2))
    }

    /// Evenly spaced samples every `step` meters, including the end.
    public func samples(every step: Double) -> [(distance: Double, coordinate: Coordinate)] {
        guard length > 0 else { return points.first.map { [(0, $0)] } ?? [] }
        var out: [(Double, Coordinate)] = []
        var d = 0.0
        while d < length { out.append((d, coordinate(at: d))); d += step }
        out.append((length, coordinate(at: length)))
        return out
    }
}

/// Google encoded-polyline format (precision 5 by default).
public enum PolylineCodec {
    public static func encode(_ coords: [Coordinate], precision: Double = 1e5) -> String {
        var out = ""
        var lastLat = 0, lastLon = 0
        for c in coords {
            let lat = Int((c.lat * precision).rounded()), lon = Int((c.lon * precision).rounded())
            encodeValue(lat - lastLat, into: &out); encodeValue(lon - lastLon, into: &out)
            lastLat = lat; lastLon = lon
        }
        return out
    }

    private static func encodeValue(_ v: Int, into out: inout String) {
        var x = v < 0 ? ~(v << 1) : (v << 1)
        while x >= 0x20 {
            out.unicodeScalars.append(Unicode.Scalar(UInt8((0x20 | (x & 0x1f)) + 63)))
            x >>= 5
        }
        out.unicodeScalars.append(Unicode.Scalar(UInt8(x + 63)))
    }

    public static func decode(_ s: String, precision: Double = 1e5) -> [Coordinate] {
        let bytes = Array(s.utf8)
        var i = 0, lat = 0, lon = 0
        var out: [Coordinate] = []
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63; i += 1
                result |= (b & 0x1f) << shift; shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : (result >> 1) }
            }
            return nil
        }
        while i < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat; lon += dLon
            out.append(Coordinate(lat: Double(lat) / precision, lon: Double(lon) / precision))
        }
        return out
    }
}
