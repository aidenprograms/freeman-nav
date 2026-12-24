import Foundation

/// A gas station with (maybe) a price, as found for this trip. Prices live in memory for the trip only.
public struct GasStation: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var coordinate: Coordinate
    /// Price per gallon for the chosen grade; nil = no price found.
    public var price: Double?
    /// When the station's price was last updated.
    public var priceUpdated: Date?
    /// Extra minutes to stop here instead of driving straight on.
    public var detourMinutes: Double
    /// Extra miles driven for the stop.
    public var detourMiles: Double
    /// Extra tolls caused by the detour (usually 0).
    public var detourTolls: Double = 0
    public var isOpen: Bool = true
    public var membersOnly: Bool = false

    public init(id: String, name: String, coordinate: Coordinate, price: Double?, priceUpdated: Date?, detourMinutes: Double,
                detourMiles: Double, detourTolls: Double = 0, isOpen: Bool = true, membersOnly: Bool = false) {
        self.id = id; self.name = name; self.coordinate = coordinate; self.price = price; self.priceUpdated = priceUpdated
        self.detourMinutes = detourMinutes; self.detourMiles = detourMiles; self.detourTolls = detourTolls
        self.isOpen = isOpen; self.membersOnly = membersOnly
    }

    public func priceAge(now: Date) -> TimeInterval? { priceUpdated.map { now.timeIntervalSince($0) } }
    /// Prices older than 48 hours never count toward a deal.
    public func priceIsFresh(now: Date) -> Bool { (priceAge(now: now) ?? .infinity) <= 48 * 3600 }
}

/// How full the tank is, in the advisor's terms.
public enum FuelBand: Sendable, Equatable {
    case notSetUp
    /// Over half.
    case high
    /// Quarter to half.
    case middle
    /// Under a quarter or under 60 miles of range.
    case low
    /// Under 30 miles of range.
    case critical
}

/// What to do about gas right now.
public enum GasAction: Sendable, Equatable {
    case nothing
    /// Search for stations once (counts toward the trip's 3).
    case search
}

/// The suggestion shown in the app (in-app only, never a phone notification).
public struct GasPing: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case beforeLeaving, greatDeal, bestStop, nearest }
    public var kind: Kind
    public var station: GasStation
    public var text: String
    public init(kind: Kind, station: GasStation, text: String) { self.kind = kind; self.station = station; self.text = text }
}

public struct GasConfig: Sendable {
    public var maxSearchesPerTrip = 3
    public var arriveReserveMiles = 40.0
    public var lowRangeMiles = 60.0
    public var criticalRangeMiles = 30.0
    public var dealCentsBelowMedian = 0.25
    public var dealMinNetSavings = 4.0
    public var maxDetourMinutes = 10.0
    /// A long stretch with no stations: check early if the gap would eat into this reserve.
    public var stretchReserveMiles = 30.0
    /// Never show a ping within this many seconds of a direction or a maneuver.
    public var quietBeforeDirection = 30.0
    public init() {}
}

/// Decides when to look for gas and when (rarely) to say something. Pure logic: the app supplies the fuel estimate,
/// the route and the stations found, and shows what this returns.
public struct GasAdvisor: Sendable {
    public var config: GasConfig
    public private(set) var searchesThisTrip = 0
    public private(set) var pinged = false
    public private(set) var pingedCritical = false
    /// "Not now": quiet for the rest of the trip.
    public private(set) var dismissed = false
    private var checkedMiddle = false

    public init(config: GasConfig = GasConfig()) { self.config = config }

    public static func band(fraction: Double?, range: Double?, config: GasConfig = GasConfig()) -> FuelBand {
        guard let fraction, let range else { return .notSetUp }
        if range < config.criticalRangeMiles { return .critical }
        if fraction < 0.25 || range < config.lowRangeMiles { return .low }
        if fraction <= 0.5 { return .middle }
        return .high
    }

    /// Whether to search now. `remainingMiles`: route miles left. `longestGapAhead`: the longest stretch ahead with no
    /// stations known (nil = unknown).
    public mutating func shouldSearch(fraction: Double?, range: Double?, remainingMiles: Double,
                                      longestGapAhead: Double? = nil, atStart: Bool) -> GasAction {
        guard searchesThisTrip < config.maxSearchesPerTrip, !dismissed || bandIsCritical(fraction, range) else { return .nothing }
        let b = Self.band(fraction: fraction, range: range, config: config)
        let want: Bool
        switch b {
        case .notSetUp:
            want = false   // never warn when the tank isn't set up; the Gas button still works
        case .high:
            // Only when the trip would end with under 40 miles left, and say so before leaving.
            want = atStart && (range ?? .infinity) - remainingMiles < config.arriveReserveMiles
        case .middle:
            want = !checkedMiddle
        case .low:
            want = !pinged
        case .critical:
            want = !pingedCritical
        }
        var early = false
        if b != .notSetUp, let gap = longestGapAhead, let range, gap > range - config.stretchReserveMiles, !pinged {
            early = true   // a long empty stretch would leave too little in the tank
        }
        guard want || early else { return .nothing }
        if b == .middle { checkedMiddle = true }
        searchesThisTrip += 1
        return .search
    }

    private func bandIsCritical(_ f: Double?, _ r: Double?) -> Bool { Self.band(fraction: f, range: r, config: config) == .critical }

    /// Net savings of stopping at `s` against the median price of the stations found, filling `gallons`.
    public static func netSavings(_ s: GasStation, median: Double, gallons: Double, mpg: Double) -> Double? {
        guard let p = s.price else { return nil }
        let detourGas = mpg > 0 ? s.detourMiles / mpg * p : 0
        return gallons * (median - p) - detourGas - s.detourTolls
    }

    public static func median(_ prices: [Double]) -> Double? {
        let v = prices.sorted()
        guard !v.isEmpty else { return nil }
        return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
    }

    public enum Sort: Sendable { case best, cheapest, closest }

    /// The list for the Gas button. Member-only stations are left out unless allowed.
    public static func ranked(_ stations: [GasStation], by sort: Sort, gallons: Double, mpg: Double, now: Date,
                              includeMembers: Bool) -> [GasStation] {
        let list = stations.filter { includeMembers || !$0.membersOnly }
        let med = median(list.filter { $0.priceIsFresh(now: now) }.compactMap(\.price))
        switch sort {
        case .closest:
            return list.sorted { $0.detourMinutes < $1.detourMinutes }
        case .cheapest:
            return list.sorted { ($0.price ?? .infinity, $0.detourMinutes) < ($1.price ?? .infinity, $1.detourMinutes) }
        case .best:
            func score(_ s: GasStation) -> Double {
                guard let med, s.priceIsFresh(now: now), let n = netSavings(s, median: med, gallons: gallons, mpg: mpg) else {
                    return -s.detourMinutes * 0.5   // no usable price: nearer is better
                }
                return n
            }
            return list.sorted { score($0) > score($1) }
        }
    }

    /// After a search: what to say, if anything. `gallonsToFill`: tank size minus the estimate.
    public mutating func ping(stations: [GasStation], fraction: Double?, range: Double?, gallonsToFill: Double, mpg: Double,
                              now: Date, includeMembers: Bool, atStart: Bool) -> GasPing? {
        let b = Self.band(fraction: fraction, range: range, config: config)
        if b == .critical {
            guard !pingedCritical else { return nil }
            let open = stations.filter { $0.isOpen && (includeMembers || !$0.membersOnly) }
            guard let s = open.min(by: { $0.detourMinutes < $1.detourMinutes }) else { return nil }
            pingedCritical = true; pinged = true
            return GasPing(kind: .nearest, station: s,
                           text: "About \(Int(range ?? 0)) miles of gas left. Nearest open station: \(s.name), \(Self.minutes(s.detourMinutes)) off the route.")
        }
        guard !pinged, !dismissed, b != .notSetUp else { return nil }
        let usable = stations.filter { (includeMembers || !$0.membersOnly) && $0.isOpen && $0.detourMinutes <= config.maxDetourMinutes }
        let fresh = usable.filter { $0.priceIsFresh(now: now) && $0.price != nil }
        let med = Self.median(fresh.compactMap(\.price))
        switch b {
        case .high:
            guard atStart, let s = Self.ranked(usable, by: .best, gallons: gallonsToFill, mpg: mpg, now: now, includeMembers: includeMembers).first else { return nil }
            pinged = true
            return GasPing(kind: .beforeLeaving, station: s,
                           text: "You'd arrive with under \(Int(config.arriveReserveMiles)) miles of gas. \(Self.describe(s, now: now, among: stations)).")
        case .middle:
            guard let med else { return nil }
            let deals = fresh.compactMap { s -> (GasStation, Double)? in
                guard let p = s.price, p <= med - config.dealCentsBelowMedian + 1e-9,
                      let n = Self.netSavings(s, median: med, gallons: gallonsToFill, mpg: mpg), n >= config.dealMinNetSavings else { return nil }
                return (s, n)
            }
            guard let (s, n) = deals.max(by: { $0.1 < $1.1 }) else { return nil }
            pinged = true
            return GasPing(kind: .greatDeal, station: s,
                           text: "Good gas price: \(Self.describe(s, now: now, among: stations)). Saves about \(TripCost.money(n)) after the detour.")
        case .low:
            guard let s = Self.ranked(usable, by: .best, gallons: gallonsToFill, mpg: mpg, now: now, includeMembers: includeMembers).first else { return nil }
            pinged = true
            return GasPing(kind: .bestStop, station: s, text: "Time for gas soon. \(Self.describe(s, now: now, among: stations)).")
        case .critical, .notSetUp:
            return nil
        }
    }

    /// "Not now": quiet for the rest of the trip.
    public mutating func notNow() { dismissed = true }

    /// A ping may show only when no direction or maneuver is close and nothing is being spoken.
    public func canShow(window: StoryGuidanceWindow, speaking: Bool, storyPlaying: Bool) -> Bool {
        if speaking || storyPlaying || window.isOffRoute { return false }
        if let d = window.nextDirectionIn, d < config.quietBeforeDirection { return false }
        if let m = window.nextManeuverIn, m < config.quietBeforeDirection { return false }
        return true
    }

    // MARK: words

    static func minutes(_ m: Double) -> String { m < 1 ? "under a minute" : "\(Int(m.rounded())) min" }

    public static func age(_ s: GasStation, now: Date) -> String {
        guard let a = s.priceAge(now: now) else { return "no price" }
        let h = Int(a / 3600)
        if h < 1 { return "updated just now" }
        if h < 48 { return "updated \(h) hr ago" }
        return "updated \(h / 24) days ago"
    }

    /// Never "cheapest within 50 miles": only "Cheapest of N stations found", and only when it is.
    public static func describe(_ s: GasStation, now: Date, among: [GasStation]) -> String {
        let price = s.price.map { String(format: "$%.2f", $0) } ?? "price unknown"
        let priced = among.filter { $0.price != nil && $0.priceIsFresh(now: now) }
        let isCheapest = s.price != nil && s.priceIsFresh(now: now) && priced.allSatisfy { $0.price! >= s.price! }
        let cheapest = isCheapest && priced.count > 1 ? " Cheapest of \(priced.count) stations found." : ""
        return "\(s.name), \(price) (\(age(s, now: now))), \(minutes(s.detourMinutes)) detour.\(cheapest)"
            .replacingOccurrences(of: "..", with: ".")
    }
}
