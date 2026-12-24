import Foundation

public struct MatchedSample: Sendable, Equatable {
    public var distanceAlong: Double
    public var segment: RoadSegment
    public var forward: Bool
}

/// Matches a route polyline (from MapKit) to OpenStreetMap road segments with a small
/// hidden-Markov model solved by Viterbi. Emission: Gaussian on distance. Transition: staying
/// on a segment or moving to a connected one is cheap; jumping to an unconnected one is costly
/// (but allowed, so gaps in the OSM data don't break the whole match).
public struct MapMatcher: Sendable {
    public var sampleSpacing = 10.0
    public var searchRadius = 20.0
    public var sigma = 5.0
    public var maxBearingDiff = 45.0
    public var connectedCost = 0.5
    public var jumpCost = 8.0

    public init() {}

    struct Candidate { var seg: RoadSegment; var forward: Bool; var emission: Double }

    /// Returns one entry per sample; nil where no road matched.
    public func match(_ line: Polyline, roads: RoadSource) -> [MatchedSample?] {
        match(line, roads: roads, range: nil)
    }

    /// Matches only the samples within `range` (meters along the line), with nil for the rest, so a long
    /// route's first miles can be matched first and the rest later. `merge` joins the parts.
    public func match(_ line: Polyline, roads: RoadSource, range: ClosedRange<Double>?) -> [MatchedSample?] {
        let all = line.samples(every: sampleSpacing)
        guard let range else { return solve(line, all, roads: roads) }
        // A sample on the boundary belongs to the first part only.
        let keep = all.indices.filter { range.contains(all[$0].distance) && !(range.lowerBound > 0 && all[$0].distance == range.lowerBound) }
        guard let lo = keep.first, let hi = keep.last else { return Array(repeating: nil, count: all.count) }
        let part = solve(line, Array(all[lo...hi]), roads: roads)
        var out = [MatchedSample?](repeating: nil, count: all.count)
        for (k, m) in part.enumerated() { out[lo + k] = m }
        return out
    }

    /// Joins matches of different stretches: each sample takes whichever part matched it.
    public static func merge(_ a: [MatchedSample?], _ b: [MatchedSample?]) -> [MatchedSample?] {
        zip(a, b).map { $0 ?? $1 }
    }

    private func solve(_ line: Polyline, _ samples: [(distance: Double, coordinate: Coordinate)], roads: RoadSource) -> [MatchedSample?] {
        var cands: [[Candidate]] = []
        for (i, s) in samples.enumerated() {
            let d1 = max(0, s.distance - 5), d2 = min(line.length, s.distance + 5)
            let routeBearing = d2 > d1 ? line.bearing(from: d1, to: d2) : (i > 0 ? Geo.bearing(samples[i - 1].coordinate, s.coordinate) : 0)
            var cs: [Candidate] = []
            for seg in roads.segments(near: s.coordinate, radius: searchRadius) {
                let dist = Geo.project(s.coordinate, ontoSegment: seg.a, seg.b).distance
                let em = -0.5 * (dist / sigma) * (dist / sigma)
                if abs(Geo.angleDiff(from: seg.bearing, to: routeBearing)) <= maxBearingDiff {
                    cs.append(Candidate(seg: seg, forward: true, emission: em))
                } else if !seg.oneway, abs(Geo.angleDiff(from: seg.bearing(forward: false), to: routeBearing)) <= maxBearingDiff {
                    cs.append(Candidate(seg: seg, forward: false, emission: em))
                }
            }
            cands.append(cs)
        }

        var result = [MatchedSample?](repeating: nil, count: samples.count)
        var i = 0
        while i < samples.count {
            // Solve each run of samples that have candidates.
            guard !cands[i].isEmpty else { i += 1; continue }
            var j = i
            while j < samples.count && !cands[j].isEmpty { j += 1 }
            var score = cands[i].map { $0.emission }
            var back: [[Int]] = [Array(repeating: -1, count: cands[i].count)]
            if j - i > 1 {
                for k in (i + 1)..<j {
                    var ns = [Double](repeating: -.infinity, count: cands[k].count)
                    var bk = [Int](repeating: 0, count: cands[k].count)
                    for (ci, c) in cands[k].enumerated() {
                        for (pi, p) in cands[k - 1].enumerated() {
                            let t = transition(p, c)
                            let v = score[pi] - t
                            if v > ns[ci] { ns[ci] = v; bk[ci] = pi }
                        }
                        ns[ci] += c.emission
                    }
                    score = ns; back.append(bk)
                }
            }
            var idx = score.indices.max(by: { score[$0] < score[$1] })!
            for k in stride(from: j - 1, through: i, by: -1) {
                let c = cands[k][idx]
                result[k] = MatchedSample(distanceAlong: samples[k].distance, segment: c.seg, forward: c.forward)
                if k > i { idx = back[k - i][idx] }
            }
            i = j
        }
        return result
    }

    func transition(_ p: Candidate, _ c: Candidate) -> Double {
        if p.seg.id == c.seg.id && p.forward == c.forward { return 0 }
        if p.seg.exitNode(forward: p.forward) == c.seg.entryNode(forward: c.forward) { return connectedCost }
        if p.seg.wayId == c.seg.wayId && p.forward == c.forward { return connectedCost * 2 }
        return jumpCost
    }
}
