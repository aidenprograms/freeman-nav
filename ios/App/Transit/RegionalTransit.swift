import CoreLocation
import Foundation
import NavCore

/// Agencies Transitous is missing (1.0.10): schedules from the weekly static files on the repo's
/// `transit-data` branch (built by .github/workflows/regional-transit.yml). Files are cached on the phone
/// and fetched again only when that agency's weekly build changes.
@MainActor
final class RegionalTransit {
    struct Agency: Decodable, Equatable {
        let id: String
        let name: String
        let short: String?
        let state: String
        let status: String
        let credit: String?
        let live: String?
        let liveStatus: String?
        let built: String?
        let end: String?
        let bbox: [Double]?

        var tag: String { "rg-\(id)" }
        var usable: Bool {
            guard status == "ok" || status == "kept-previous", let end, bbox?.count == 4 else { return false }
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd"; f.timeZone = TimeZone(identifier: "UTC")
            return end >= f.string(from: Date())
        }
        func covers(_ c: CLLocationCoordinate2D, marginDegrees m: Double = 0.03) -> Bool {
            guard let b = bbox, b.count == 4 else { return false }
            return c.latitude >= b[0] - m && c.latitude <= b[2] + m && c.longitude >= b[1] - m && c.longitude <= b[3] + m
        }
    }
    private struct Manifest: Decodable { let agencies: [Agency] }

    private(set) var agencies: [Agency] = []
    private var manifestFetched = Date.distantPast
    private var indexes: [String: (built: String, index: RegionalIndex)] = [:]
    private var stopFiles: [String: [RegionalStopEvent]] = [:]

    static var base: URL? {
        BuildConfig.gitHubRepo.flatMap { URL(string: "https://raw.githubusercontent.com/\($0)/transit-data/") }
    }
    private static let cacheDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("regional", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    // MARK: files

    func loadManifest() async {
        guard Date().timeIntervalSince(manifestFetched) > 6 * 3600, let base = Self.base else { return }
        let cached = Self.cacheDir.appendingPathComponent("manifest.json")
        if agencies.isEmpty, let d = try? Data(contentsOf: cached), let m = try? JSONDecoder().decode(Manifest.self, from: d) {
            agencies = m.agencies
        }
        if let r = try? await TransitClient.shared.get(base.appendingPathComponent("manifest.json")),
           let m = try? JSONDecoder().decode(Manifest.self, from: r.0) {
            agencies = m.agencies
            manifestFetched = Date()
            try? r.0.write(to: cached)
        }
    }

    func agency(tag: String) -> Agency? { agencies.first { $0.tag == tag } }

    private func cachedFile(_ path: String, built: String) async throws -> Data {
        guard let base = Self.base else { throw TransitClient.Failure.notConfigured }
        let safeBuilt = built.filter { $0.isNumber }
        let local = Self.cacheDir.appendingPathComponent("\(safeBuilt)/\(path)")
        if let d = try? Data(contentsOf: local) { return d }
        let (d, _) = try await TransitClient.shared.get(base.appendingPathComponent(path))
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: local)
        return d
    }

    func index(_ a: Agency) async throws -> RegionalIndex {
        let built = a.built ?? ""
        if let c = indexes[a.id], c.built == built { return c.index }
        let idx = try RegionalIndex.decode(try await cachedFile("\(a.id)/index.json", built: built))
        indexes[a.id] = (built, idx)
        return idx
    }

    func events(_ a: Agency, stop: RegionalIndex.Stop) async throws -> [RegionalStopEvent] {
        let key = "\(a.id)/\(a.built ?? "")/\(stop.key)"
        if let e = stopFiles[key] { return e }
        let e = try RegionalStopEvent.decodeFile(try await cachedFile("\(a.id)/s/\(stop.key).json", built: a.built ?? ""))
        if stopFiles.count > 300 { stopFiles.removeAll() }
        stopFiles[key] = e
        return e
    }

    // MARK: stops near a place

    /// Walking estimate: straight line plus a quarter for streets, at 1.3 m/s.
    static func walk(_ meters: Double) -> (seconds: TimeInterval, meters: Double) { (meters * 1.25 / 1.3, meters * 1.25) }

    private func near(_ idx: RegionalIndex, _ c: CLLocationCoordinate2D, radius: Double, limit: Int) -> [(RegionalIndex.Stop, Double)] {
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return idx.stops
            .map { ($0, here.distance(from: CLLocation(latitude: $0.coordinate.lat, longitude: $0.coordinate.lon))) }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
            .prefix(limit).map { $0 }
    }

    // MARK: what the screens ask for

    func departures(near c: CLLocationCoordinate2D, now: Date) async -> [TransitDeparture] {
        await loadManifest()
        var out: [TransitDeparture] = []
        for a in agencies where a.usable && a.covers(c) {
            guard let idx = try? await index(a) else { continue }
            for (s, _) in near(idx, c, radius: 500, limit: 6) {
                guard let ev = try? await events(a, stop: s) else { continue }
                out += (try? RegionalSchedule.departures(at: s, events: ev, index: idx, now: now, window: 3 * 3600)) ?? []
            }
        }
        return out
    }

    /// Direct trips (one ride) on any agency that serves both ends.
    func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, time: Date, arriveBy: Bool) async -> [TransitItinerary] {
        await loadManifest()
        var out: [TransitItinerary] = []
        for a in agencies where a.usable && a.covers(from) && a.covers(to) {
            guard let idx = try? await index(a) else { continue }
            func candidates(_ c: CLLocationCoordinate2D) async -> [RegionalSchedule.Candidate] {
                var list: [RegionalSchedule.Candidate] = []
                for (s, d) in near(idx, c, radius: 800, limit: 6) {
                    guard let ev = try? await events(a, stop: s) else { continue }
                    let w = Self.walk(d)
                    list.append(.init(stop: s, events: ev, walkSeconds: d < 15 ? 0 : w.seconds, walkMeters: w.meters))
                }
                return list
            }
            let o = await candidates(from), d = await candidates(to)
            guard !o.isEmpty, !d.isEmpty else { continue }
            out += (try? RegionalSchedule.directTrips(from: o, to: d, from: Coordinate(lat: from.latitude, lon: from.longitude),
                                                     to: Coordinate(lat: to.latitude, lon: to.longitude), index: idx,
                                                     time: time, arriveBy: arriveBy, limit: 5, fetchedAt: Date())) ?? []
        }
        return out
    }

    /// Live times for regional legs, only from agencies whose feed passed its check ("live").
    func applyLive(to its: inout [TransitItinerary], now: Date) async -> [String] {
        var notes: [String] = []
        let tags = Set(its.flatMap(\.transitLegs).compactMap(\.trip).filter { $0.feedTag.hasPrefix("rg-") }.map(\.feedTag))
        for tag in tags {
            guard let a = agency(tag: tag), a.liveStatus == "live", let s = a.live, let url = URL(string: s) else { continue }
            let trips = Set(its.flatMap(\.transitLegs).compactMap(\.trip).filter { $0.feedTag == tag }.map(\.agencyTripID))
            do {
                let (d, _) = try await TransitClient.shared.get(url)
                let feed = try RealtimeFeedDecoder.decode(d, onlyTrips: trips)
                for i in its.indices { LiveOverlay.apply(feed: feed, agencyTag: tag, receivedAt: Date(), to: &its[i]) }
            } catch {
                notes.append("\(a.short ?? a.name) live times unavailable right now; showing the schedule.")
            }
        }
        return notes
    }
}
