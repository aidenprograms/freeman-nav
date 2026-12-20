import Foundation

/// One row of a compact road file (schema 2, built by data/road_packs.py): up to 32 consecutive
/// segments of one OSM way that share a name, a class and speed limits.
public struct RoadPiece: Sendable {
    public var wayId: Int64
    /// Number of the first segment within the way.
    public var firstSegment: Int64
    /// Node ids, latitudes, longitudes (1e-7 degrees): zigzag-delta varints, deltas restarting for each run.
    public var shape: [UInt8]
    public var highway: String
    public var oneway: Bool
    public var name: String?
    public var ref: String?
    public var maxspeedForwardMph: Double?
    public var maxspeedBackwardMph: Double?
    /// Applies to the last segment only: lanes are marked where the way ends.
    public var turnLanesForward: String?
    /// Applies to the first segment only: where a driver going backward leaves the way.
    public var turnLanesBackward: String?

    public init(wayId: Int64, firstSegment: Int64, shape: [UInt8], highway: String, oneway: Bool, name: String? = nil, ref: String? = nil,
                maxspeedForwardMph: Double? = nil, maxspeedBackwardMph: Double? = nil,
                turnLanesForward: String? = nil, turnLanesBackward: String? = nil) {
        self.wayId = wayId; self.firstSegment = firstSegment; self.shape = shape
        self.highway = highway; self.oneway = oneway; self.name = name; self.ref = ref
        self.maxspeedForwardMph = maxspeedForwardMph; self.maxspeedBackwardMph = maxspeedBackwardMph
        self.turnLanesForward = turnLanesForward; self.turnLanesBackward = turnLanesBackward
    }

    /// Empty if the shape is damaged.
    public var segments: [RoadSegment] {
        guard let v = Self.unpack(shape) else { return [] }
        let n = v.count / 3
        guard n >= 2 else { return [] }
        func point(_ i: Int) -> Coordinate { Coordinate(lat: Double(v[n + i]) / 1e7, lon: Double(v[2 * n + i]) / 1e7) }
        var out: [RoadSegment] = []
        out.reserveCapacity(n - 1)
        for i in 0..<(n - 1) {
            let id = RoadSegment.stableId(way: wayId, number: firstSegment + Int64(i))
            let forwardLanes: String? = i == n - 2 ? turnLanesForward : nil
            let backwardLanes: String? = i == 0 ? turnLanesBackward : nil
            out.append(RoadSegment(id: id, wayId: wayId, startNode: v[i], endNode: v[i + 1], a: point(i), b: point(i + 1),
                                   highway: highway, oneway: oneway, name: name, ref: ref,
                                   maxspeedForwardMph: maxspeedForwardMph, maxspeedBackwardMph: maxspeedBackwardMph,
                                   turnLanesForward: forwardLanes, turnLanesBackward: backwardLanes))
        }
        return out
    }

    /// Three equal-length runs of numbers, or nil if the bytes don't hold exactly that.
    static func unpack(_ bytes: [UInt8]) -> [Int64]? {
        var out: [Int64] = [], z: UInt64 = 0, shift: UInt64 = 0
        for b in bytes {
            guard shift < 64 else { return nil }
            z |= UInt64(b & 127) << shift
            if b & 128 != 0 { shift += 7; continue }
            let half = Int64(bitPattern: z >> 1)
            out.append(z & 1 == 0 ? half : ~half)
            z = 0; shift = 0
        }
        guard shift == 0, out.count % 3 == 0 else { return nil }
        let n = out.count / 3
        for i in out.indices where i % max(n, 1) != 0 { out[i] = out[i] &+ out[i - 1] }
        return out
    }
}

extension RoadSegment {
    /// The same for a segment in every road file. OSM ways have at most 2,000 nodes.
    public static func stableId(way: Int64, number: Int64) -> Int64 { way << 12 | number }
}

/// Several road files used as one. A way found in an earlier file is taken from there alone, so a
/// road that is in both a state pack and the highways file isn't seen twice.
public struct LayeredRoadSource: RoadSource {
    /// Where only highways are known, a car further than this from one is probably on a street the
    /// file doesn't have, such as a frontage road. Showing nothing beats showing the highway's limit.
    public static let highwaysOnlyRadius = 12.0

    /// Files with every road, best first.
    public var detailed: [any RoadSource]
    public var highways: (any RoadSource)?

    public init(detailed: [any RoadSource], highways: (any RoadSource)?) {
        self.detailed = detailed; self.highways = highways
    }

    public func segments(near c: Coordinate, radius: Double) -> [RoadSegment] {
        var out: [RoadSegment] = [], ways = Set<Int64>()
        func add(_ found: [RoadSegment]) {
            let new = found.filter { !ways.contains($0.wayId) }
            ways.formUnion(new.map(\.wayId))
            out += new
        }
        for s in detailed { add(s.segments(near: c, radius: radius)) }
        if let highways { add(highways.segments(near: c, radius: min(radius, Self.highwaysOnlyRadius))) }
        return out
    }
}

/// roads-index.json in the roads-v2 release: what the app can download.
public struct RoadIndex: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        public var file: String
        public var bytes: Int64
        public var sha256: String
        public var builtAt: String

        enum CodingKeys: String, CodingKey { case id, name, file, bytes, sha256, builtAt = "built_at" }
        public init(id: String, name: String, file: String, bytes: Int64, sha256: String, builtAt: String) {
            self.id = id; self.name = name; self.file = file; self.bytes = bytes; self.sha256 = sha256; self.builtAt = builtAt
        }
        public var isBase: Bool { id == "base" }
    }

    public static let supportedSchema = 2
    public var schemaVersion: Int
    public var files: [File]

    enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", files }
    public init(files: [File]) { schemaVersion = Self.supportedSchema; self.files = files }

    /// Usable only if this app can read the files and their names are plain file names.
    public var isValid: Bool {
        let plain = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        return schemaVersion == Self.supportedSchema && Set(files.map(\.id)).count == files.count && files.contains(where: \.isBase)
            && files.allSatisfy { $0.bytes > 0 && $0.sha256.count == 64 && $0.file.hasSuffix(".sqlite") && $0.file.allSatisfy(plain.contains) }
    }

    /// Newer versions of the installed files.
    public func updates(for installed: [File]) -> [File] {
        files.filter { f in installed.contains { $0.id == f.id && $0.sha256 != f.sha256 } }
    }
}
