import XCTest
@testable import NavCore

final class CompactRoadsTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        let c = Array(hex)
        return stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...($0 + 1)]), radix: 16)! }
    }
    /// Same bytes as data/test_road_packs.py, so the builder and the app agree.
    private let vector = "8090dfc04a0eb98fdfc04aaee788874380cb8d9403d20fd1bfa88b0480e59a77cfea93a605d00ffea2e2da12fd8f9de91a"

    func testDecodesWhatTheBuilderWrites() {
        let p = RoadPiece(wayId: 77, firstSegment: 32, shape: bytes(vector), highway: "primary", oneway: false, name: "Main",
                          maxspeedForwardMph: 35, maxspeedBackwardMph: 25, turnLanesForward: "left|through", turnLanesBackward: "through|right")
        let s = p.segments
        XCTAssertEqual(s.map(\.startNode) + [s.last!.endNode], [10_000_000_000, 10_000_000_007, 42, 9_000_000_001])
        XCTAssertEqual(s.map(\.a.lat) + [s.last!.b.lat], [42.3736, 42.3737001, -12.5, 0])
        XCTAssertEqual(s.map(\.a.lon) + [s.last!.b.lon], [-71.1097, -71.1096, 179.9999999, -180])
        XCTAssertEqual(s.map(\.id), [32, 33, 34].map { RoadSegment.stableId(way: 77, number: $0) })
        XCTAssertEqual(Set(s.map(\.wayId)), [77])
        XCTAssertEqual(s.map { $0.maxspeed(forward: true) }, [35, 35, 35])
        XCTAssertEqual(s.map { $0.maxspeed(forward: false) }, [25, 25, 25])
        // Lanes belong to the end of the way in each direction, and must not swap.
        XCTAssertEqual(s.map(\.turnLanesForward), [nil, nil, "left|through"])
        XCTAssertEqual(s.map(\.turnLanesBackward), ["through|right", nil, nil])
    }

    func testDamagedShapesGiveNoRoads() {
        func count(_ b: [UInt8]) -> Int { RoadPiece(wayId: 1, firstSegment: 0, shape: b, highway: "primary", oneway: false).segments.count }
        XCTAssertEqual(count(bytes(vector)), 3)
        for bad in [[], [2, 2, 2], [2, 2, 2, 2], Array(bytes(vector).dropLast()), [UInt8](repeating: 255, count: 40)] as [[UInt8]] {
            XCTAssertEqual(count(bad), 0)
        }
    }

    private func road(_ way: Int64, x: Double, _ highway: String, mph: Double?, name: String) -> RoadSegment {
        RoadSegment(id: RoadSegment.stableId(way: way, number: 0), wayId: way, startNode: way * 10, endNode: way * 10 + 1,
                    a: Frame.p(x, -500), b: Frame.p(x, 500), highway: highway, oneway: true, name: name,
                    maxspeedForwardMph: mph, maxspeedBackwardMph: nil)
    }
    private func limit(x: Double, _ roads: LayeredRoadSource) -> Int? {
        SpeedLimitResolver().limit(at: LocationFix(coordinate: Frame.p(x, 0), course: 0, speed: 15, timestamp: 0), roads: roads)?.mph
    }

    func testARoadInTwoFilesComesFromTheDetailedOne() {
        let roads = LayeredRoadSource(detailed: [InMemoryRoadSource([road(1, x: 0, "motorway", mph: 55, name: "new")])],
                                      highways: InMemoryRoadSource([road(1, x: 0, "motorway", mph: 65, name: "old"), road(2, x: 5, "trunk", mph: 50, name: "only here")]))
        XCTAssertEqual(roads.segments(near: Frame.p(0, 0), radius: 20).compactMap(\.name).sorted(), ["new", "only here"])
        XCTAssertEqual(limit(x: 0, roads), 55)
    }

    func testAFrontageRoadDoesNotGetTheHighwaysLimit() {
        let highway = road(1, x: 0, "motorway", mph: 65, name: "I-93"), frontage = road(2, x: 18, "residential", mph: 25, name: "Frontage Rd")
        let highwaysOnly = LayeredRoadSource(detailed: [], highways: InMemoryRoadSource([highway]))
        XCTAssertNil(limit(x: 18, highwaysOnly))
        XCTAssertEqual(limit(x: 8, highwaysOnly), 65)   // outer lane of the highway itself
        let withState = LayeredRoadSource(detailed: [InMemoryRoadSource([highway, frontage])], highways: InMemoryRoadSource([highway]))
        XCTAssertEqual(limit(x: 18, withState), 25)
    }

    func testIndex() throws {
        let sha = String(repeating: "a", count: 64)
        let json = """
        {"schema_version": 2, "files": [
          {"id": "base", "name": "Highways, all states", "file": "base-aaaaaaaaaaaa.sqlite", "bytes": 5, "sha256": "\(sha)", "built_at": "2026-12-20T00:00:00+00:00", "segments": 9},
          {"id": "ohio", "name": "Ohio", "file": "ohio-aaaaaaaaaaaa.sqlite", "bytes": 7, "sha256": "\(sha)", "built_at": "2026-12-20T00:00:00+00:00", "segments": 9}]}
        """
        let index = try JSONDecoder().decode(RoadIndex.self, from: Data(json.utf8))
        XCTAssertTrue(index.isValid)
        XCTAssertEqual(index.files.map(\.isBase), [true, false])

        var old = index.files[1]; old.sha256 = String(repeating: "b", count: 64)
        XCTAssertEqual(index.updates(for: [index.files[0], old]).map(\.id), ["ohio"])
        XCTAssertEqual(index.updates(for: [index.files[0]]), [])

        var bad = index; bad.files[1].file = "../roads.sqlite"
        XCTAssertFalse(bad.isValid)
        bad = index; bad.schemaVersion = 3
        XCTAssertFalse(bad.isValid)
        bad = index; bad.files.removeFirst()
        XCTAssertFalse(bad.isValid)
    }
}
