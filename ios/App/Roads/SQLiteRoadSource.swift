import Foundation
import SQLite3
import NavCore

/// Read-only access to roads.sqlite (built by data/build_roads.py). Schema contract lives in
/// that script's docstring; the nearby query here is also exercised by data/test_build_roads.py.
final class SQLiteRoadSource: RoadSource, @unchecked Sendable {
    static let supportedSchema = 1

    private var db: OpaquePointer?
    private let lock = NSLock()
    let meta: [String: String]

    init(url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw RoadDBError.cannotOpen
        }
        db = handle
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
        meta = m
        guard Int(m["schema_version"] ?? "") == Self.supportedSchema else {
            sqlite3_close(handle); db = nil
            throw RoadDBError.wrongSchema(m["schema_version"] ?? "none")
        }
    }

    deinit { sqlite3_close(db) }

    func segments(near c: Coordinate, radius: Double) -> [RoadSegment] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [] }
        let dLat = radius / 111_195.0
        let dLon = radius / (111_195.0 * max(0.2, cos(c.lat * .pi / 180)))
        let sql = """
        SELECT s.id, s.way_id, s.start_node, s.end_node, s.lat1, s.lon1, s.lat2, s.lon2, s.highway, s.oneway,
               s.name, s.ref, s.maxspeed_fwd_mph, s.maxspeed_bwd_mph, s.turn_lanes_fwd, s.turn_lanes_bwd
        FROM segments_rtree r JOIN segments s ON s.id = r.id
        WHERE r.max_lat >= ? AND r.min_lat <= ? AND r.max_lon >= ? AND r.min_lon <= ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, c.lat - dLat)
        sqlite3_bind_double(stmt, 2, c.lat + dLat)
        sqlite3_bind_double(stmt, 3, c.lon - dLon)
        sqlite3_bind_double(stmt, 4, c.lon + dLon)

        func text(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        func double(_ i: Int32) -> Double? { sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, i) }

        var out: [RoadSegment] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let seg = RoadSegment(
                id: sqlite3_column_int64(stmt, 0), wayId: sqlite3_column_int64(stmt, 1),
                startNode: sqlite3_column_int64(stmt, 2), endNode: sqlite3_column_int64(stmt, 3),
                a: Coordinate(lat: sqlite3_column_double(stmt, 4), lon: sqlite3_column_double(stmt, 5)),
                b: Coordinate(lat: sqlite3_column_double(stmt, 6), lon: sqlite3_column_double(stmt, 7)),
                highway: text(8) ?? "road", oneway: sqlite3_column_int(stmt, 9) != 0,
                name: text(10), ref: text(11),
                maxspeedForwardMph: double(12), maxspeedBackwardMph: double(13),
                turnLanesForward: text(14), turnLanesBackward: text(15))
            if Geo.project(c, ontoSegment: seg.a, seg.b).distance <= radius { out.append(seg) }
        }
        return out
    }
}

enum RoadDBError: LocalizedError {
    case cannotOpen, wrongSchema(String), notConfigured
    var errorDescription: String? {
        switch self {
        case .cannotOpen: return "The road database could not be opened."
        case .wrongSchema(let v): return "The road database has an unsupported format (schema \(v))."
        case .notConfigured: return "This build doesn't know where to download the road database."
        }
    }
}

/// Downloads roads.sqlite from the GitHub release on first launch (Wi-Fi only by default).
@MainActor
@Observable
final class RoadDatabase {
    enum Status: Equatable { case missing, downloading(Double), ready(String), failed(String) }

    private(set) var status: Status = .missing
    private(set) var source: SQLiteRoadSource?

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("roads.sqlite")
    }

    func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { status = .missing; return }
        do {
            let s = try SQLiteRoadSource(url: fileURL)
            source = s
            status = .ready(s.meta["built_at"] ?? "")
        } catch {
            source = nil
            status = .failed(error.localizedDescription)
        }
    }

    func download(allowCellular: Bool = false) async {
        guard let url = BuildConfig.roadsDatabaseURL else { status = .failed(RoadDBError.notConfigured.localizedDescription); return }
        status = .downloading(0)
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = allowCellular
        config.timeoutIntervalForResource = 60 * 30
        let session = URLSession(configuration: config)
        do {
            let (tmp, response) = try await session.download(from: url, delegate: nil)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            // Validate before replacing the current file.
            _ = try SQLiteRoadSource(url: tmp)
            source = nil
            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.moveItem(at: tmp, to: fileURL)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var dest = fileURL; try? dest.setResourceValues(values)
            load()
        } catch {
            status = .failed(error.localizedDescription)
            DebugLog.shared.write("roads download failed: \(error.localizedDescription)")
        }
    }
}
