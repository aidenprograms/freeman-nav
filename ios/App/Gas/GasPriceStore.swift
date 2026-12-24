import Foundation
import NavCore
import Observation

/// The automatic gas price (no key, no searches): EIA's weekly averages from the repo's `gas-data` branch (a copy is
/// built in), the state found on the phone from bundled outlines, and the driver's own fill-ups.
///
/// Only the price file is ever downloaded. The trip's location, state and fill-ups never leave the phone.
@MainActor
@Observable
final class GasPriceStore {
    private(set) var file: GasPriceFile?
    private(set) var fillUps: [FillUp] = []
    /// Set when a downloaded file was refused; the last good one stays in use.
    private(set) var lastProblem: String?
    @ObservationIgnored private var locator: StateLocator?
    @ObservationIgnored private var stateCache: [String: String?] = [:]
    /// Called when anything that changes a trip's price arrives (the outlines finished loading, a new file, a fill-up).
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init() {
        let bundled = Bundle.main.url(forResource: "gas-prices", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        file = GasPriceFile.best(bundled: bundled, downloaded: try? Data(contentsOf: Self.downloaded))
        fillUps = Self.load("fill-ups.json") ?? []
        DebugLog.shared.write(file.map { "gas price file loaded: week \($0.week), \($0.areas.count) areas" } ?? "gas price file NOT loaded")
        // The outlines are about 1 MB: read them off the main thread.
        loading = Task {
            let l = await Task.detached(priority: .utility) { () -> StateLocator? in
                guard let url = Bundle.main.url(forResource: "us-states", withExtension: "json"), let d = try? Data(contentsOf: url) else { return nil }
                return try? StateLocator(data: d)
            }.value
            locator = l
            if l == nil { DebugLog.shared.write("state outlines NOT loaded: no area gas price") }
            onChange?()
        }
    }

    /// Waits for the state outlines (screenshots; real trips just reprice when they arrive).
    func ready() async { await loading?.value }

    // MARK: files

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Gas", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static var downloaded: URL { dir.appendingPathComponent("gas-prices.json") }

    static var url: URL? {
        BuildConfig.gitHubRepo.flatMap { URL(string: "https://raw.githubusercontent.com/\($0)/gas-data/gas-prices.json") }
    }

    /// At most once a day: fetch the published price file. A damaged, impossible or older file is refused.
    func refreshIfDue(now: Date = Date()) async {
        let key = "gasPricesChecked"
        if let last = UserDefaults.standard.object(forKey: key) as? Date, now.timeIntervalSince(last) < 86_400 { return }
        guard let url = Self.url, let (d, _) = try? await TransitClient.shared.get(url) else { return }
        UserDefaults.standard.set(now, forKey: key)
        do {
            let fresh = try GasPriceFile.load(d, replacing: file)
            lastProblem = nil
            guard fresh != file else { return }
            try? d.write(to: Self.downloaded, options: .atomic)
            file = fresh
            DebugLog.shared.write("gas price file updated: week \(fresh.week)")
            onChange?()
        } catch {
            lastProblem = "A new gas price file was refused; the previous one (week of \(file?.week ?? "?")) is still in use."
            DebugLog.shared.write("gas price file refused: \(error)")
        }
    }

    // MARK: prices

    func state(at c: Coordinate) -> String? {
        let key = String(format: "%.3f,%.3f", c.lat, c.lon)
        if let s = stateCache[key] { return s }
        guard let locator else { return nil }
        let s = locator.state(latitude: c.lat, longitude: c.lon)
        stateCache[key] = s
        return s
    }

    func area(at c: Coordinate, grade: FuelGrade) -> AreaPrice? {
        file?.areaPrice(state: state(at: c), latitude: c.lat, longitude: c.lon, grade: grade)
    }

    /// The price a trip starting at `c` uses: typed by hand, else the area average moved by nearby fill-ups.
    func quote(at c: Coordinate?, grade: FuelGrade, vehicle: VehicleCost, now: Date = Date()) -> GasPriceQuote? {
        let a = c.flatMap { area(at: $0, grade: grade) }
        let f = c.flatMap { FillUps.difference(fillUps, latitude: $0.lat, longitude: $0.lon, now: now) }
        return GasPriceQuote.resolve(vehicle: vehicle, area: a, fillUps: f)
    }

    // MARK: fill-ups (on this iPhone only)

    func addFillUp(price: Double, grade: FuelGrade, at c: Coordinate, now: Date = Date()) {
        guard let estimate = area(at: c, grade: grade)?.price else { return }
        fillUps.insert(FillUp(date: now, latitude: c.lat, longitude: c.lon, grade: grade, price: price, estimate: estimate), at: 0)
        Self.save(fillUps, "fill-ups.json")
        onChange?()
    }

    func deleteFillUps(_ ids: Set<UUID>) {
        fillUps.removeAll { ids.contains($0.id) }
        Self.save(fillUps, "fill-ups.json")
        onChange?()
    }

    func deleteAllFillUps() { deleteFillUps(Set(fillUps.map(\.id))) }

    private static func load<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ v: T, _ name: String) {
        if let d = try? JSONEncoder().encode(v) {
            try? d.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        }
    }
}
