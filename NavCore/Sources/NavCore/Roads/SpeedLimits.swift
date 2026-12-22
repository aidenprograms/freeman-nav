import Foundation

public struct SpeedLimitResult: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable { case posted, estimated }
    public var mph: Int
    public var source: Source
    public var segmentId: Int64
    public init(mph: Int, source: Source, segmentId: Int64) { self.mph = mph; self.source = source; self.segmentId = segmentId }
}

/// Looks up the speed limit for the road under the car.
public struct SpeedLimitResolver: Sendable {
    public var radius = 25.0
    public var maxBearingDiff = 45.0

    /// Conservative US defaults by road class, shown only as "~estimate" in gray.
    public static let estimates: [String: Int] = [
        "motorway": 65, "motorway_link": 45, "trunk": 55, "trunk_link": 40,
        "primary": 40, "primary_link": 30, "secondary": 35, "secondary_link": 30,
        "tertiary": 30, "tertiary_link": 25, "unclassified": 30, "residential": 25,
        "living_street": 15, "service": 15,
    ]

    public init() {}

    /// - Parameter preferred: segment ids on the matched route; preferred when among candidates.
    public func limit(at fix: LocationFix, roads: RoadSource, preferred: Set<Int64> = []) -> SpeedLimitResult? {
        var best: (score: Double, seg: RoadSegment, forward: Bool)?
        for seg in roads.segments(near: fix.coordinate, radius: radius) {
            let dist = Geo.project(fix.coordinate, ontoSegment: seg.a, seg.b).distance
            var forward = true
            if let c = fix.course {
                if abs(Geo.angleDiff(from: seg.bearing, to: c)) <= maxBearingDiff { forward = true }
                else if !seg.oneway && abs(Geo.angleDiff(from: seg.bearing(forward: false), to: c)) <= maxBearingDiff { forward = false }
                else { continue }
            }
            let score = dist - (preferred.contains(seg.id) ? 15 : 0)
            if best == nil || score < best!.score { best = (score, seg, forward) }
        }
        guard let b = best else { return nil }
        if let posted = b.seg.maxspeed(forward: b.forward) {
            return SpeedLimitResult(mph: Int(posted.rounded()), source: .posted, segmentId: b.seg.id)
        }
        if let est = Self.estimates[b.seg.highway] {
            return SpeedLimitResult(mph: est, source: .estimated, segmentId: b.seg.id)
        }
        return nil
    }

    /// Parses an OSM maxspeed value. "35 mph" -> 35; bare numbers are km/h per OSM convention.
    public static func parseMaxspeedMph(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let num = Double(s.prefix { $0.isNumber || $0 == "." })
        guard let n = num, n > 0 else { return nil }
        if s.contains("mph") { return n }
        if s.contains("knots") { return n * 1.15078 }
        return n / 1.609344
    }
}
