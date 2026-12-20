import Foundation

/// One node-to-node piece of an OpenStreetMap way, as stored in roads.sqlite.
/// "Forward" always means travelling from `a` to `b`. The OSM pipeline reverses oneway=-1
/// ways, so a oneway segment is always forward-only.
public struct RoadSegment: Sendable, Equatable, Hashable {
    public var id: Int64
    public var wayId: Int64
    public var startNode: Int64
    public var endNode: Int64
    public var a: Coordinate
    public var b: Coordinate
    public var highway: String
    public var oneway: Bool
    public var name: String?
    public var ref: String?
    /// Posted limits in mph, already resolved per direction by the pipeline.
    public var maxspeedForwardMph: Double?
    public var maxspeedBackwardMph: Double?
    /// Raw turn:lanes strings per direction ("left|through|through;right").
    public var turnLanesForward: String?
    public var turnLanesBackward: String?

    public init(id: Int64, wayId: Int64, startNode: Int64, endNode: Int64, a: Coordinate, b: Coordinate,
                highway: String, oneway: Bool = false, name: String? = nil, ref: String? = nil,
                maxspeedForwardMph: Double? = nil, maxspeedBackwardMph: Double? = nil,
                turnLanesForward: String? = nil, turnLanesBackward: String? = nil) {
        self.id = id; self.wayId = wayId; self.startNode = startNode; self.endNode = endNode
        self.a = a; self.b = b; self.highway = highway; self.oneway = oneway; self.name = name; self.ref = ref
        self.maxspeedForwardMph = maxspeedForwardMph; self.maxspeedBackwardMph = maxspeedBackwardMph
        self.turnLanesForward = turnLanesForward; self.turnLanesBackward = turnLanesBackward
    }

    public var bearing: Double { Geo.bearing(a, b) }
    public var length: Double { Geo.distance(a, b) }

    public func bearing(forward: Bool) -> Double { forward ? bearing : Geo.normalize(bearing + 180) }
    public func maxspeed(forward: Bool) -> Double? { forward ? maxspeedForwardMph : maxspeedBackwardMph }
    public func turnLanes(forward: Bool) -> String? { forward ? turnLanesForward : turnLanesBackward }
    /// Node you reach at the end of the segment in this direction.
    public func exitNode(forward: Bool) -> Int64 { forward ? endNode : startNode }
    public func entryNode(forward: Bool) -> Int64 { forward ? startNode : endNode }
}

/// Read access to the road database. The app implements this over SQLite (SQLiteRoadSource);
/// tests use InMemoryRoadSource.
public protocol RoadSource: Sendable {
    func segments(near c: Coordinate, radius: Double) -> [RoadSegment]
}

/// Simple grid-indexed in-memory source, for tests and small areas.
public final class InMemoryRoadSource: RoadSource, @unchecked Sendable {
    private var cells: [Int64: [RoadSegment]] = [:]
    private let cellDeg = 0.002   // ~200 m

    public init(_ segments: [RoadSegment]) {
        for s in segments {
            let (x0, y0) = cell(s.a), (x1, y1) = cell(s.b)
            for x in min(x0, x1)...max(x0, x1) { for y in min(y0, y1)...max(y0, y1) { cells[key(x, y), default: []].append(s) } }
        }
    }

    private func cell(_ c: Coordinate) -> (Int64, Int64) { (Int64((c.lon / cellDeg).rounded(.down)), Int64((c.lat / cellDeg).rounded(.down))) }
    private func key(_ x: Int64, _ y: Int64) -> Int64 { (x &* 1_000_003) &+ y }

    public func segments(near c: Coordinate, radius: Double) -> [RoadSegment] {
        let r = Int64((radius / 200).rounded(.up)) + 1
        let (cx, cy) = cell(c)
        var seen = Set<Int64>(), out: [RoadSegment] = []
        for x in (cx - r)...(cx + r) { for y in (cy - r)...(cy + r) {
            for s in cells[key(x, y)] ?? [] where !seen.contains(s.id) {
                seen.insert(s.id)
                if Geo.project(c, ontoSegment: s.a, s.b).distance <= radius { out.append(s) }
            }
        } }
        return out
    }
}
