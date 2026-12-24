import Foundation
import MapKit
import NavCore
import Observation

/// Trip cost on the phone: the toll file (bundled, plus a newer copy from the repo's `toll-data` branch at most once
/// a week), how the driver pays, the car, and a private history of trip costs. Only the toll file is ever fetched:
/// no route, location or setting leaves the phone.
@MainActor
@Observable
final class TollStore {
    private(set) var data: TollData?
    private var estimator: TollEstimator?
    /// Set when a downloaded file was refused; the last good file stays in use.
    private(set) var lastProblem: String?

    var payment: TollPayment? {
        didSet { UserDefaults.standard.set(payment?.rawValue, forKey: "tollPayment"); if payment != oldValue { onChange?() } }
    }
    /// Called when the payment or the car changes, so every route's cost is redone at once.
    @ObservationIgnored var onChange: (() -> Void)?
    /// The gas price for a trip starting at a point (GasPriceStore: typed, fill-ups, or the area average).
    @ObservationIgnored var priceQuote: ((Coordinate?) -> GasPriceQuote?)?
    /// The one-time "How do you pay tolls?" question has been asked.
    var askedPayment: Bool {
        didSet { UserDefaults.standard.set(askedPayment, forKey: "tollPaymentAsked") }
    }
    var vehicle: VehicleCost {
        didSet { Self.save(vehicle, "vehicle.json"); if vehicle != oldValue { onChange?() } }
    }
    private(set) var history: [CostRecord] = []

    struct CostRecord: Codable, Identifiable, Equatable {
        var id = UUID()
        var date: Date
        var destination: String
        var tolls: String
        var tollAmount: Double?
        var energy: Double?
        var total: String
        /// Ended by hand before reaching the destination (gas is for what was driven).
        var unfinished: Bool? = nil
    }

    init() {
        payment = UserDefaults.standard.string(forKey: "tollPayment").flatMap(TollPayment.init(rawValue:))
        askedPayment = UserDefaults.standard.bool(forKey: "tollPaymentAsked")
        vehicle = Self.load("vehicle.json") ?? VehicleCost()
        history = Self.load("cost-history.json") ?? []
        loadFiles()
    }

    // MARK: toll file

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tolls", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static var downloaded: URL { dir.appendingPathComponent("tolls.json") }

    private func loadFiles() {
        var best: TollData?
        if let url = Bundle.main.url(forResource: "tolls", withExtension: "json"), let d = try? Data(contentsOf: url) {
            best = try? TollData.load(d)
        }
        if let d = try? Data(contentsOf: Self.downloaded), let newer = try? TollData.load(d, replacing: best),
           newer.version >= (best?.version ?? "") {
            best = newer
        }
        use(best)
    }

    private func use(_ d: TollData?) {
        data = d
        estimator = d.map(TollEstimator.init(data:))
        DebugLog.shared.write(d.map { "toll file loaded: version \($0.version), \($0.points.count) points" } ?? "toll file NOT loaded: trip cost shows gas only")
    }

    static var base: URL? {
        BuildConfig.gitHubRepo.flatMap { URL(string: "https://raw.githubusercontent.com/\($0)/toll-data/") }
    }

    /// At most once a week: fetch the published toll file. A damaged file, an impossible price or a missing agency
    /// is refused and the last good file stays. Works fine offline.
    func refreshIfDue(now: Date = Date()) async {
        let key = "tollDataChecked"
        if let last = UserDefaults.standard.object(forKey: key) as? Date, now.timeIntervalSince(last) < 7 * 86_400 { return }
        guard let base = Self.base else { return }
        guard let (d, _) = try? await TransitClient.shared.get(base.appendingPathComponent("tolls.json")) else { return }
        UserDefaults.standard.set(now, forKey: key)
        do {
            let fresh = try TollData.load(d, replacing: data)
            guard fresh.version >= (data?.version ?? "") else { return }
            try? d.write(to: Self.downloaded, options: .atomic)
            use(fresh)
            lastProblem = nil
        } catch {
            lastProblem = "A new toll price file was refused (\(error)); the previous one is still in use."
        }
    }

    // MARK: costs

    /// Tolls for a drive. Without a payment choice, the lowest estimate (the card shows the range).
    func tolls(for route: MKRoute, departure: Date = Date()) -> (estimate: TollEstimate, high: TollEstimate?)? {
        guard let estimator else { return nil }
        let line = NavRoute(route).polyline
        if let payment {
            return (estimator.estimate(route: line, departure: departure, duration: route.expectedTravelTime,
                                       payment: payment, mapKitHasTolls: route.hasTolls), nil)
        }
        let r = estimator.range(route: line, departure: departure, duration: route.expectedTravelTime, mapKitHasTolls: route.hasTolls)
        return (r.low, r.high.amount != r.low.amount ? r.high : nil)
    }

    /// Always a cost for a driving route: without the toll file, tolls are "price unknown" when MapKit says
    /// the route has them and "none" otherwise, so the gas part (or what's missing for it) still shows.
    func cost(for route: MKRoute, departure: Date = Date()) -> RouteCost {
        // The gas price for where this route starts (worked out on the phone).
        let quote = priceQuote?(NavRoute(route).polyline.points.first)
        let car = priceQuote == nil ? vehicle : vehicle.priced(quote)
        let energy = car.cost(meters: route.distance, seconds: route.expectedTravelTime)
        guard let t = tolls(for: route, departure: departure) else {
            let tolls = TollEstimate(items: [], status: route.hasTolls ? .unknown : .none, notIncluded: [], stale: [], mapKitDisagrees: false)
            return RouteCost(trip: TripCost(tolls: tolls, energy: energy, energyWord: car.energyWord), highTolls: nil,
                             seconds: route.expectedTravelTime, missing: car.missing, quote: quote, car: car)
        }
        if t.estimate.mapKitDisagrees {
            DebugLog.shared.write("tolls: our match and MapKit disagree on \(route.name): \(t.estimate.label), MapKit hasTolls=\(route.hasTolls)")
        }
        return RouteCost(trip: TripCost(tolls: t.estimate, energy: energy, energyWord: car.energyWord),
                         highTolls: t.high, seconds: route.expectedTravelTime, missing: car.missing, quote: quote, car: car)
    }

    /// One debug-log line per route: what was known and what the card shows. Never the MPG or price values.
    func logCost(_ c: RouteCost, route: MKRoute, index: Int) {
        let v = vehicle
        let file = data.map { "loaded v\($0.version)" } ?? "not loaded"
        DebugLog.shared.write("cost[route \(index)]: toll file \(file), payment \(payment?.rawValue ?? "not chosen"), car \(v.kind.rawValue), "
            + "mpg \(v.mpg != nil || (v.mpgCity != nil && v.mpgHighway != nil) ? "set" : "not set"), "
            + "price \((v.kind == .gas ? v.pricePerGallon : v.pricePerKWh) != nil ? "set" : "not set"), "
            + "gas price \(Self.sourceWord(c.quote)), "
            + "shown \"\(c.line)\"\(c.missing.map { ", gas missing: \($0.rawValue)" } ?? "")")
    }

    /// Where the gas price came from, for the debug log (never the price or the place).
    static func sourceWord(_ q: GasPriceQuote?) -> String {
        switch q?.source {
        case nil: return "none"
        case .manual: return "typed"
        case .area(let a): return "area \(a.kind.rawValue) week \(a.week)"
        case .fillUps(let a, _, let n): return "area \(a.kind.rawValue) week \(a.week) + \(n) fill-ups"
        }
    }

    func agencyNotes(_ ids: Set<String>) -> [TollAgency] { data?.agencies.filter { ids.contains($0.id) } ?? [] }

    // MARK: history

    func record(destination: String, cost: RouteCost, unfinished: Bool = false) {
        let c = cost.trip
        history.insert(CostRecord(date: Date(), destination: destination, tolls: c.tolls.label, tollAmount: c.tolls.amount,
                                  energy: c.energy, total: c.headline, unfinished: unfinished ? true : nil), at: 0)
        Self.save(history, "cost-history.json")
    }

    func clearHistory() {
        history = []
        Self.save(history, "cost-history.json")
    }

    private static func load<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ v: T, _ name: String) {
        if let d = try? JSONEncoder().encode(v) { try? d.write(to: dir.appendingPathComponent(name), options: .atomic) }
    }
}

/// A route's cost as the card shows it.
struct RouteCost: Equatable {
    var trip: TripCost
    /// With no payment chosen yet: the highest toll estimate (the card shows low–high).
    var highTolls: TollEstimate?
    var seconds: Double
    /// What the car still needs for the gas part (the card says so, and tapping opens that field).
    var missing: VehicleCost.Missing? = nil
    /// Where the gas price came from, and the car with that price filled in (used again while driving).
    var quote: GasPriceQuote? = nil
    var car: VehicleCost? = nil

    /// "$14.60 gas, Boston average, Dec 21": shown under the cost line when the price wasn't typed by hand.
    func priceLine(now: Date = Date()) -> String? {
        guard let e = trip.energy, let q = quote, q.source != .manual else { return nil }
        return "\(TripCost.money(e)) gas, \(q.text(now: now))"
    }

    /// The short estimate in the driving bar: "$14.60 gas", "$18.00 total", "$3.40 tolls". nil when nothing is known.
    var drivingLabel: String? {
        let t = trip.tolls
        if let e = trip.energy {
            if t.status == .none { return "\(TripCost.money(e)) \(trip.energyWord)" }
            return "\(trip.isFloor ? "At least " : "")\(TripCost.money(trip.knownTotal)) total"
        }
        switch t.status {
        case .none: return nil
        case .unknown: return "Tolls: price unknown"
        default: return t.amount.map { "\(trip.isFloor ? "At least " : "")\(TripCost.money($0)) tolls" }
        }
    }

    /// The line under a route's time.
    var line: String {
        if let high = highTolls, let lo = trip.tolls.amount, let hi = high.amount {
            let tolls = "Tolls \(TripCost.money(lo))–\(TripCost.money(hi))"
            return trip.energy.map { "\(tolls) + \(TripCost.money($0)) \(trip.energyWord)" } ?? tolls
        }
        return trip.headline
    }
}
