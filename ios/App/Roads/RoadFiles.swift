import Foundation
import SQLite3
import NavCore

/// A read-only SQLite road file with one "roads near here" query, prepared once.
/// Subclasses supply the SQL (parameters: south, north, west, east) and turn a row into segments.
class RoadFileReader: RoadSource, @unchecked Sendable {
    let meta: [String: String]
    private let db: OpaquePointer
    private let statement: OpaquePointer
    private let lock = NSLock()

    init(url: URL, schema: Int, sql: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw RoadDBError.cannotOpen
        }
        var m: [String: String] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT key, value FROM meta", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) {
                    m[String(cString: k)] = String(cString: v)
                }
            }
        }
        sqlite3_finalize(stmt)
        guard Int(m["schema_version"] ?? "") == schema else {
            sqlite3_close(handle)
            throw RoadDBError.wrongSchema(m["schema_version"] ?? "none")
        }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &query, nil) == SQLITE_OK, let query else {
            sqlite3_close(handle)
            throw RoadDBError.cannotOpen
        }
        meta = m
        db = handle
        statement = query
    }

    deinit {
        sqlite3_finalize(statement)
        sqlite3_close(db)
    }

    func read(_ row: Row) -> [RoadSegment] { [] }

    final func segments(near c: Coordinate, radius: Double) -> [RoadSegment] {
        lock.lock(); defer { lock.unlock() }
        let dLat = radius / 111_195.0
        let dLon = radius / (111_195.0 * max(0.2, cos(c.lat * .pi / 180)))
        sqlite3_bind_double(statement, 1, c.lat - dLat)
        sqlite3_bind_double(statement, 2, c.lat + dLat)
        sqlite3_bind_double(statement, 3, c.lon - dLon)
        sqlite3_bind_double(statement, 4, c.lon + dLon)
        defer { sqlite3_reset(statement) }
        var out: [RoadSegment] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            out += read(Row(statement: statement)).filter { Geo.project(c, ontoSegment: $0.a, $0.b).distance <= radius }
        }
        return out
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func optionalDouble(_ i: Int32) -> Double? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : double(i) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
        func bytes(_ i: Int32) -> [UInt8] {
            guard let p = sqlite3_column_blob(statement, i) else { return [] }
            return Array(UnsafeRawBufferPointer(start: p, count: Int(sqlite3_column_bytes(statement, i))))
        }
    }
}

/// roads.sqlite (schema 1, data/build_roads.py): every road in the four original areas.
final class OriginalRoadFile: RoadFileReader, @unchecked Sendable {
    init(url: URL) throws {
        try super.init(url: url, schema: 1, sql: """
        SELECT s.seq, s.way_id, s.start_node, s.end_node, s.lat1, s.lon1, s.lat2, s.lon2, s.highway, s.oneway,
               s.name, s.ref, s.maxspeed_fwd_mph, s.maxspeed_bwd_mph, s.turn_lanes_fwd, s.turn_lanes_bwd
        FROM segments_rtree r JOIN segments s ON s.id = r.id
        WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?
        """)
    }

    override func read(_ r: Row) -> [RoadSegment] {
        [RoadSegment(id: RoadSegment.stableId(way: r.int(1), number: r.int(0)), wayId: r.int(1), startNode: r.int(2), endNode: r.int(3),
                     a: Coordinate(lat: r.double(4), lon: r.double(5)), b: Coordinate(lat: r.double(6), lon: r.double(7)),
                     highway: r.text(8) ?? "road", oneway: r.int(9) != 0, name: r.text(10), ref: r.text(11),
                     maxspeedForwardMph: r.optionalDouble(12), maxspeedBackwardMph: r.optionalDouble(13),
                     turnLanesForward: r.text(14), turnLanesBackward: r.text(15))]
    }
}

/// A state pack or the highways file (schema 2, data/road_packs.py; its NEARBY_SQL is this query).
final class CompactRoadFile: RoadFileReader, @unchecked Sendable {
    init(url: URL) throws {
        try super.init(url: url, schema: RoadIndex.supportedSchema, sql: """
        SELECT p.way_id, p.seq, p.shape, a.highway, a.oneway, a.name, a.ref, a.maxspeed_fwd_mph, a.maxspeed_bwd_mph,
               p.turn_lanes_fwd, p.turn_lanes_bwd
        FROM pieces_rtree r JOIN pieces p ON p.id = r.id JOIN attrs a ON a.id = p.attr_id
        WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?
        """)
    }

    override func read(_ r: Row) -> [RoadSegment] {
        RoadPiece(wayId: r.int(0), firstSegment: r.int(1), shape: r.bytes(2), highway: r.text(3) ?? "road", oneway: r.int(4) != 0,
                  name: r.text(5), ref: r.text(6), maxspeedForwardMph: r.optionalDouble(7), maxspeedBackwardMph: r.optionalDouble(8),
                  turnLanesForward: r.text(9), turnLanesBackward: r.text(10)).segments
    }
}

enum RoadDBError: LocalizedError {
    case cannotOpen, wrongSchema(String), notConfigured, badIndex, damaged
    var errorDescription: String? {
        switch self {
        case .cannotOpen: return "The road database could not be opened."
        case .wrongSchema(let v): return "The road database has an unsupported format (schema \(v))."
        case .notConfigured: return "This build doesn't know where to download the road data."
        case .badIndex: return "The list of road data couldn't be read. An app update may be needed."
        case .damaged: return "The download was damaged. Please try again."
        }
    }
}
