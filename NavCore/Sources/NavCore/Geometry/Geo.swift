import Foundation

/// A WGS-84 coordinate. NavCore never imports CoreLocation so it can be tested on Linux;
/// the app layer converts CLLocationCoordinate2D <-> Coordinate.
public struct Coordinate: Equatable, Hashable, Sendable, Codable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public enum Geo {
    public static let earthRadius = 6_371_008.8
    public static let metersPerMile = 1609.344
    public static let metersPerFoot = 0.3048

    @inline(__always) static func rad(_ d: Double) -> Double { d * .pi / 180 }
    @inline(__always) static func deg(_ r: Double) -> Double { r * 180 / .pi }

    /// Great-circle distance in meters.
    public static func distance(_ a: Coordinate, _ b: Coordinate) -> Double {
        let dLat = rad(b.lat - a.lat), dLon = rad(b.lon - a.lon)
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(rad(a.lat)) * cos(rad(b.lat)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from a to b, degrees clockwise from north in [0, 360).
    public static func bearing(_ a: Coordinate, _ b: Coordinate) -> Double {
        let φ1 = rad(a.lat), φ2 = rad(b.lat), Δλ = rad(b.lon - a.lon)
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return normalize(deg(atan2(y, x)))
    }

    public static func normalize(_ d: Double) -> Double {
        let r = d.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// Signed smallest difference to - from, in (-180, 180]. Positive = clockwise (a right turn).
    public static func angleDiff(from: Double, to: Double) -> Double {
        var d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    /// Point at `distance` meters along `bearing` from `origin`.
    public static func destination(from origin: Coordinate, bearing: Double, distance: Double) -> Coordinate {
        let δ = distance / earthRadius, θ = rad(bearing)
        let φ1 = rad(origin.lat), λ1 = rad(origin.lon)
        let φ2 = asin(sin(φ1) * cos(δ) + cos(φ1) * sin(δ) * cos(θ))
        let λ2 = λ1 + atan2(sin(θ) * sin(δ) * cos(φ1), cos(δ) - sin(φ1) * sin(φ2))
        return Coordinate(lat: deg(φ2), lon: deg(λ2))
    }

    /// Projects p onto segment a-b using a local equirectangular approximation (accurate to
    /// well under a meter at segment lengths a navigation app deals with).
    /// Returns the closest point, the fraction t in [0,1] along a-b, and the distance in meters.
    public static func project(_ p: Coordinate, ontoSegment a: Coordinate, _ b: Coordinate)
        -> (point: Coordinate, t: Double, distance: Double)
    {
        let k = cos(rad(a.lat))
        let ax = 0.0, ay = 0.0
        let bx = rad(b.lon - a.lon) * k * earthRadius, by = rad(b.lat - a.lat) * earthRadius
        let px = rad(p.lon - a.lon) * k * earthRadius, py = rad(p.lat - a.lat) * earthRadius
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        var t = len2 > 0 ? ((px - ax) * dx + (py - ay) * dy) / len2 : 0
        t = max(0, min(1, t))
        let cx = ax + t * dx, cy = ay + t * dy
        let dist = ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
        let point = Coordinate(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
        return (point, t, dist)
    }
}
