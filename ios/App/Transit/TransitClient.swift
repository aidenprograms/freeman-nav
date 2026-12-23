import CoreLocation
import Foundation
import NavCore

/// Network access for transit.
/// - Every request names the app, its version and the project's page (Transitous's usage policy).
/// - Identical requests already on their way share one call.
/// - A server that fails is left alone for a while (30 s, then 60, 120, up to 5 min).
/// - Feeds with keys go through our Worker; the keys never reach the phone.
actor TransitClient {
    static let shared = TransitClient()

    static let projectURL = "https://github.com/aidenprograms/freeman-nav"
    static var userAgent: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return "FreemanNav/\(v) (+\(projectURL))"
    }

    enum Failure: LocalizedError, Equatable {
        case offline, server(Int), backingOff, notConfigured, badData

        var errorDescription: String? {
            switch self {
            case .offline: return "No internet connection."
            case .server(let code): return "The transit service had a problem (\(code))."
            case .backingOff: return "The transit service isn't answering; trying again shortly."
            case .notConfigured: return "Live times for this agency aren't set up yet."
            case .badData: return "The transit service sent data the app couldn't read."
            }
        }
    }

    private var inflight: [URL: Task<(Data, HTTPURLResponse), Error>] = [:]
    private var backoff: [String: (until: Date, count: Int)] = [:]
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    func get(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        if let t = inflight[url] { return try await t.value }
        let host = url.host ?? ""
        if let b = backoff[host], b.until > Date() { throw Failure.backingOff }
        let session = self.session
        let ua = Self.userAgent
        let task = Task { () throws -> (Data, HTTPURLResponse) in
            var req = URLRequest(url: url)
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            let (d, r) = try await session.data(for: req)
            guard let h = r as? HTTPURLResponse else { throw Failure.badData }
            return (d, h)
        }
        inflight[url] = task
        defer { inflight[url] = nil }
        do {
            let (d, h) = try await task.value
            if h.statusCode == 503, String(decoding: d.prefix(200), as: UTF8.self).contains("not configured") { throw Failure.notConfigured }
            if h.statusCode == 429 || h.statusCode >= 500 { failed(host); throw Failure.server(h.statusCode) }
            if h.statusCode >= 400 { throw Failure.server(h.statusCode) }
            backoff[host] = nil
            return (d, h)
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: throw Failure.offline
            default: failed(host); throw Failure.server(0)
            }
        }
    }

    private func failed(_ host: String) {
        let n = (backoff[host]?.count ?? 0) + 1
        backoff[host] = (Date().addingTimeInterval(min(300, 30 * pow(2, Double(n - 1)))), n)
    }

    // MARK: Transitous (MOTIS 2)

    static let transitous = URL(string: "https://api.transitous.org/api/v5/")!

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, time: Date, arriveBy: Bool) async throws -> [TransitItinerary] {
        var c = URLComponents(url: Self.transitous.appendingPathComponent("plan"), resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "fromPlace", value: "\(from.latitude),\(from.longitude)"),
            .init(name: "toPlace", value: "\(to.latitude),\(to.longitude)"),
            .init(name: "time", value: Self.iso(time)),
            .init(name: "arriveBy", value: arriveBy ? "true" : "false"),
            .init(name: "numItineraries", value: "5"),
        ]
        let (d, _) = try await get(c.url!)
        do { return try TransitousDecoder.itineraries(d, fetchedAt: Date()) } catch { throw Failure.badData }
    }

    /// Departures (or arrivals) at a stop, or near a point.
    func stopTimes(stop: String? = nil, near: CLLocationCoordinate2D? = nil, radius: Int = 500, time: Date, arriveBy: Bool = false, count: Int = 20) async throws -> [TransitDeparture] {
        var c = URLComponents(url: Self.transitous.appendingPathComponent("stoptimes"), resolvingAgainstBaseURL: false)!
        var q: [URLQueryItem] = [.init(name: "time", value: Self.iso(time)), .init(name: "n", value: String(count)),
                                 .init(name: "arriveBy", value: arriveBy ? "true" : "false")]
        if let stop { q.append(.init(name: "stopId", value: stop)) }
        if let near { q += [.init(name: "center", value: "\(near.latitude),\(near.longitude)"), .init(name: "radius", value: String(radius))] }
        c.queryItems = q
        let (d, _) = try await get(c.url!)
        do { return try TransitousDecoder.stopTimes(d, fetchedAt: Date()) } catch { throw Failure.badData }
    }

    // MARK: our Worker (keys stay there)

    private func worker(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard let base = BuildConfig.etaServerURL else { throw Failure.notConfigured }
        var c = URLComponents(url: base.appendingPathComponent("transit/v1/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }

    private static let idAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:"))
    private static func seg(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: idAllowed) ?? s }

    func mbtaTrip(_ tripID: String) async throws -> (WorkerReport, Date) {
        let (d, _) = try await get(try worker("mbta/trip/" + Self.seg(tripID)))
        return (try decode(d), Date())
    }

    func mbtaAlerts(routes: [String]) async throws -> WorkerReport {
        let (d, _) = try await get(try worker("mbta/alerts", query: [.init(name: "route", value: routes.sorted().joined(separator: ","))]))
        return try decode(d)
    }

    func ctaTrain(stop: String) async throws -> (WorkerReport, Date) {
        let (d, _) = try await get(try worker("cta/train/" + Self.seg(stop)))
        return (try decode(d), Date())
    }

    func ctaBus(stop: String, route: String?) async throws -> (WorkerReport, Date) {
        let (d, _) = try await get(try worker("cta/bus/" + Self.seg(stop), query: route.map { [.init(name: "rt", value: $0)] } ?? []))
        return (try decode(d), Date())
    }

    /// Metra's feed through our Worker (its license: apps must not fetch from Metra directly).
    /// Returns the feed and when the Worker fetched it from Metra.
    func metraFeed(onlyTrips: Set<String>) async throws -> (RealtimeFeed, Date) {
        let (d, h) = try await get(try worker("metra/tripupdates"))
        let age = Double(h.value(forHTTPHeaderField: "x-age-sec") ?? "") ?? 0
        do { return (try RealtimeFeedDecoder.decode(d, onlyTrips: onlyTrips), Date().addingTimeInterval(-age)) } catch { throw Failure.badData }
    }

    private func decode(_ d: Data) throws -> WorkerReport {
        do { return try WorkerReport.decode(d) } catch { throw Failure.badData }
    }

    // MARK: feeds without keys, fetched directly

    /// Pace's whole-system feed (about 500 KB): parsed here, only for the trips asked about.
    func paceFeed(onlyTrips: Set<String>) async throws -> (RealtimeFeed, Date) {
        let (d, _) = try await get(URL(string: "https://tmweb.pacebus.com/TMGTFSRealTimeWebService/tripupdate/tripupdates.pb")!)
        do { return (try RealtimeFeedDecoder.decode(d, onlyTrips: onlyTrips), Date()) } catch { throw Failure.badData }
    }

    /// One Amtrak train from Amtraker (unofficial).
    func amtraker(train: String) async throws -> ([AmtrakerTrain], Date) {
        guard train.allSatisfy(\.isNumber), !train.isEmpty else { return ([], Date()) }
        let (d, _) = try await get(URL(string: "https://api-v3.amtraker.com/v3/trains/\(train)")!)
        do { return (try AmtrakerTrain.decode(d), Date()) } catch { throw Failure.badData }
    }

    func ctaAlerts(routes: [String]) async throws -> [TransitAlert] {
        var c = URLComponents(string: "https://www.transitchicago.com/api/1.0/alerts.aspx")!
        c.queryItems = [.init(name: "routeid", value: routes.sorted().joined(separator: ",")),
                        .init(name: "activeonly", value: "true"), .init(name: "outputType", value: "JSON")]
        let (d, _) = try await get(c.url!)
        do { return try CTAAlerts.decode(d) } catch { throw Failure.badData }
    }
}
