import Foundation

/// One toll on a trip.
public struct TollItem: Sendable, Equatable {
    public var name: String
    public var agency: String
    public var agencyName: String
    /// nil = the official price isn't known.
    public var price: Double?
    public var distanceAlong: Double
    /// When the toll is passed (decides which price period applies).
    public var when: Date
}

/// What the route card says about tolls. Never a guess and never $0 for an unknown toll.
public enum TollStatus: Sendable, Equatable {
    /// No tolls found and MapKit agrees.
    case none
    /// Every toll matched and priced.
    case exact(Double)
    /// Some tolls priced, some not: the trip costs at least this.
    case atLeast(Double)
    /// MapKit says the route has tolls but none could be priced.
    case unknown
    /// Tolls matched though MapKit reported none: shown as "about".
    case about(Double)
}

public struct TollEstimate: Sendable, Equatable {
    public var items: [TollItem]
    public var status: TollStatus
    /// Charges the trip meets but the estimate leaves out (e.g. Manhattan's congestion zone).
    public var notIncluded: [String]
    /// Agencies whose prices haven't been checked in 6 months.
    public var stale: [String]
    /// True when our match and MapKit disagree (logged by the app).
    public var mapKitDisagrees: Bool

    public init(items: [TollItem], status: TollStatus, notIncluded: [String] = [], stale: [String] = [], mapKitDisagrees: Bool = false) {
        self.items = items; self.status = status; self.notIncluded = notIncluded; self.stale = stale; self.mapKitDisagrees = mapKitDisagrees
    }

    /// Money to the cent (sums of cents drift in floating point: 5.799999 must be 5.80).
    public static func cents(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    public var knownTotal: Double { TollEstimate.cents(items.compactMap(\.price).reduce(0, +)) }

    /// "$3.40", "At least $3.40", "Has tolls, price unknown", "About $3.40", "No tolls".
    public var label: String {
        switch status {
        case .none: return "No tolls"
        case .exact(let v): return TripCost.money(v)
        case .atLeast(let v): return "At least \(TripCost.money(v))"
        case .unknown: return "Has tolls, price unknown"
        case .about(let v): return "About \(TripCost.money(v))"
        }
    }

    /// Dollars that are certain to be part of the cost (0 when unknown).
    public var amount: Double? {
        switch status {
        case .none: return 0
        case .exact(let v), .atLeast(let v), .about(let v): return v
        case .unknown: return nil
        }
    }

    public var isComplete: Bool {
        if case .exact = status { return notIncluded.isEmpty }
        if case .none = status { return notIncluded.isEmpty }
        return false
    }
}

public struct TollEstimator: Sendable {
    public let matcher: TollMatcher
    public init(data: TollData) { matcher = TollMatcher(data: data) }

    /// - Parameters:
    ///   - route: the route's line.
    ///   - departure: when the trip starts; each toll is priced at the time it's reached.
    ///   - duration: expected trip time in seconds (spread evenly by distance).
    ///   - mapKitHasTolls: Apple's own flag for the route.
    ///   - now: for the 6-month staleness check.
    public func estimate(route: Polyline, departure: Date, duration: Double, payment: TollPayment,
                         mapKitHasTolls: Bool, now: Date = Date()) -> TollEstimate {
        let data = matcher.data
        let passes = matcher.passages(along: route)
        let length = max(route.length, 1)
        func when(_ d: Double) -> Date { departure.addingTimeInterval(duration * d / length) }

        var items: [TollItem] = []
        var notIncluded: [String] = []
        // Entry/exit systems: entry code and the last toll point passed in that system.
        var open: [String: (entry: TollMatcher.Passage, last: TollMatcher.Passage)] = [:]

        for p in passes {
            let pt = p.point
            let agencyName = data.agency(pt.agency)?.name ?? pt.agency
            switch pt.kind {
            case "zone":
                if !notIncluded.contains(pt.name) { notIncluded.append(pt.name) }
            case "ticket":
                guard let sys = pt.system else { continue }
                if let o = open[sys] { open[sys] = (o.entry, p) } else { open[sys] = (p, p) }
            default:
                let price = pt.price.flatMap { key in
                    period(data.prices[key], at: when(p.distanceAlong), agency: pt.agency)?.rates?.price(payment)
                }
                items.append(TollItem(name: pt.name, agency: pt.agency, agencyName: agencyName, price: price,
                                      distanceAlong: p.distanceAlong, when: when(p.distanceAlong)))
            }
        }
        for (sys, o) in open {
            let entry = o.entry.point, exit = o.last.point
            var price: Double?
            if o.entry != o.last, let e = entry.code, let x = exit.code,
               let per = period(data.systems[sys], at: when(o.entry.distanceAlong), agency: entry.agency) {
                // A pair of exits costs the same in either direction (Maine Turnpike), so the table lists each pair once.
                price = (per.matrix?[e]?[x] ?? per.matrix?[x]?[e])?.rates.price(payment)
            }
            let name = o.entry == o.last ? entry.name : "\(entry.name) to \(exit.name)"
            items.append(TollItem(name: name, agency: entry.agency, agencyName: data.agency(entry.agency)?.name ?? entry.agency,
                                  price: price, distanceAlong: o.entry.distanceAlong, when: when(o.entry.distanceAlong)))
        }
        items.sort { $0.distanceAlong < $1.distanceAlong }

        // Unknown-price points only count as evidence when Apple also says the route has tolls.
        if !mapKitHasTolls { items.removeAll { $0.price == nil } }
        let known = TollEstimate.cents(items.compactMap(\.price).reduce(0, +))
        let anyUnknown = items.contains { $0.price == nil }
        let status: TollStatus
        var disagrees = false
        if items.isEmpty {
            status = mapKitHasTolls ? .unknown : .none
            disagrees = mapKitHasTolls
        } else if !mapKitHasTolls {
            status = .about(known)
            disagrees = true
        } else if anyUnknown {
            status = known > 0 ? .atLeast(known) : .unknown
        } else {
            status = .exact(known)
        }
        let used = Set(items.map(\.agency))
        let stale = data.stale(at: now).filter { used.contains($0.id) }.map(\.name)
        return TollEstimate(items: items, status: status, notIncluded: notIncluded, stale: stale, mapKitDisagrees: disagrees)
    }

    /// Lowest and highest estimate over every payment type (before the driver has chosen one).
    public func range(route: Polyline, departure: Date, duration: Double, mapKitHasTolls: Bool, now: Date = Date())
        -> (low: TollEstimate, high: TollEstimate)
    {
        let all = TollPayment.allCases.map {
            estimate(route: route, departure: departure, duration: duration, payment: $0, mapKitHasTolls: mapKitHasTolls, now: now)
        }
        let byAmount = all.sorted { ($0.amount ?? 0) < ($1.amount ?? 0) }
        return (byAmount.first!, byAmount.last!)
    }

    /// The price period in force at `date` in the agency's own time zone.
    func period(_ periods: [TollPricePeriod]?, at date: Date, agency: String) -> TollPricePeriod? {
        guard let periods else { return nil }
        let tz = matcher.data.agency(agency).flatMap { TimeZone(identifier: $0.timeZone) } ?? TimeZone(identifier: "America/New_York")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return periods.first { $0.covers(day) }
    }
}
