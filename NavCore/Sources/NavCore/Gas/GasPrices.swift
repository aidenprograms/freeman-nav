import Foundation

public enum FuelGrade: String, Codable, Sendable, CaseIterable {
    case regular, midgrade, premium, diesel
    /// Which tax column applies.
    var taxFuel: String { self == .diesel ? "diesel" : "gasoline" }
}

/// EIA's weekly average retail prices, as published by the repo's `gas-data` branch (tools/gas/build.py).
/// The app has a copy built in, so it works on first launch and offline; a newer copy replaces it only if it passes
/// the same checks. The phone works out the area itself: no location is ever sent anywhere.
public struct GasPriceFile: Codable, Sendable, Equatable {
    public struct Price: Codable, Sendable, Equatable {
        public var price: Double
        /// The Monday of EIA's survey week, yyyy-MM-dd.
        public var week: String
    }
    public struct Area: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case city, state, region }
        public var id: String
        public var kind: Kind
        public var name: String
        public var state: String?
        public var states: [String]?
        public var lat: Double?
        public var lon: Double?
        public var radiusKm: Double?
        public var prices: [String: Price]
    }
    public struct Tax: Codable, Sendable, Equatable {
        public var asOf: String
        public var sheet: String?
        public var source: String
        public var weightsYear: String?
        /// fuel ("gasoline"/"diesel") → state → $/gal, total state taxes and fees.
        public var state: [String: [String: Double]]
        /// fuel → region key ("2", "5xCA") → fuel-sold-weighted average of its states' taxes.
        public var region: [String: [String: Double]]
        public var names: [String: String]?
    }
    public struct Sources: Codable, Sendable, Equatable {
        public var gasoline: String
        public var diesel: String
        public var note: String?
    }

    public var format: Int
    public var week: String
    public var built: String?
    public var sources: Sources
    public var areas: [Area]
    public var tax: Tax

    public enum LoadError: Error, Equatable {
        case damaged, unknownFormat(Int), impossiblePrice(String, Double), noRegions, older(String, than: String)
    }

    static let priceRange = 1.0...10.0

    /// Decodes and checks a file. With `replacing`, a file older than the one in use is refused.
    public static func load(_ data: Data, replacing current: GasPriceFile? = nil) throws -> GasPriceFile {
        guard let f = try? JSONDecoder().decode(GasPriceFile.self, from: data) else { throw LoadError.damaged }
        guard f.format == 1 else { throw LoadError.unknownFormat(f.format) }
        for a in f.areas {
            for (g, p) in a.prices where !priceRange.contains(p.price) { throw LoadError.impossiblePrice("\(a.id) \(g)", p.price) }
        }
        guard f.areas.contains(where: { $0.kind == .region }) else { throw LoadError.noRegions }
        for (_, byState) in f.tax.state { for (_, v) in byState where !(0...1.5).contains(v) { throw LoadError.damaged } }
        if let current, f.week < current.week { throw LoadError.older(f.week, than: current.week) }
        return f
    }

    /// The built-in copy, or a downloaded one if it's valid and at least as new.
    public static func best(bundled: Data?, downloaded: Data?) -> GasPriceFile? {
        let b = bundled.flatMap { try? load($0) }
        if let d = downloaded, let newer = try? load(d, replacing: b) { return newer }
        return b
    }

    static func km(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
        Geo.distance(Coordinate(lat: a, lon: b), Coordinate(lat: c, lon: d)) / 1_000
    }

    /// The average to start from, for a trip starting at this point: the EIA city (same state, within its
    /// radius), then the state, then the region adjusted for this state's tax. Diesel has only regions and
    /// California. nil outside the 50 states and DC.
    public func areaPrice(state: String?, latitude: Double, longitude: Double, grade: FuelGrade) -> AreaPrice? {
        guard let state else { return nil }
        let g = grade.rawValue
        let cities = areas.filter { a in
            guard a.kind == .city, a.state == state, a.prices[g] != nil, let la = a.lat, let lo = a.lon else { return false }
            return Self.km(latitude, longitude, la, lo) <= (a.radiusKm ?? 40)
        }
        if let c = cities.min(by: { Self.km(latitude, longitude, $0.lat!, $0.lon!) < Self.km(latitude, longitude, $1.lat!, $1.lon!) }),
           let p = c.prices[g] {
            return AreaPrice(price: p.price, kind: .city, name: c.name, week: p.week, taxAdjustment: nil, stateName: nil)
        }
        if let s = areas.first(where: { $0.kind == .state && $0.state == state }), let p = s.prices[g] {
            return AreaPrice(price: p.price, kind: .state, name: s.name, week: p.week, taxAdjustment: nil, stateName: nil)
        }
        // The smallest region with this state and grade ("West Coast except California" before "West Coast").
        let regions = areas.filter { $0.kind == .region && ($0.states ?? []).contains(state) && $0.prices[g] != nil }
        guard let r = regions.min(by: { ($0.states?.count ?? 0) < ($1.states?.count ?? 0) }), let p = r.prices[g] else { return nil }
        let key = String(r.id.dropFirst("region:".count))
        var adj: Double?
        if let mine = tax.state[grade.taxFuel]?[state], let avg = tax.region[grade.taxFuel]?[key] {
            adj = mine - avg
        }
        return AreaPrice(price: p.price + (adj ?? 0), kind: .region, name: r.name, week: p.week, taxAdjustment: adj,
                         stateName: adj == nil ? nil : (tax.names?[state] ?? state))
    }
}

/// One area's average, ready to use.
public struct AreaPrice: Sendable, Equatable {
    public var price: Double
    public var kind: GasPriceFile.Area.Kind
    public var name: String
    public var week: String
    /// Region prices only: this state's tax minus the region's average tax ($/gal).
    public var taxAdjustment: Double?
    public var stateName: String?

    /// "Boston average", "Midwest average, adjusted for Illinois tax".
    public var label: String {
        if let stateName, taxAdjustment != nil { return "\(name) average, adjusted for \(stateName) tax" }
        return "\(name) average"
    }

    public var weekDate: Date? { Self.day(week) }
    /// "Dec 21" (English month names, as the rest of the app).
    public var dateText: String {
        let parts = week.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return week }
        let m = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][parts[1] - 1]
        return "\(m) \(parts[2])"
    }
    /// Over 3 weeks since EIA's survey week.
    public func isOld(now: Date) -> Bool {
        guard let d = weekDate else { return true }
        return now.timeIntervalSince(d) > 21 * 86_400
    }

    static func day(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var c = DateComponents(); c.year = p[0]; c.month = p[1]; c.day = p[2]
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)
    }
}

/// The price a trip uses, and where it came from. Order: the price typed by hand (when "Use area price" is off),
/// then the area average moved by the driver's own fill-ups nearby, then the area average.
public struct GasPriceQuote: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case manual
        case area(AreaPrice)
        case fillUps(AreaPrice, difference: Double, count: Int)
    }
    public var price: Double
    public var source: Source

    public static func resolve(vehicle v: VehicleCost, area: AreaPrice?, fillUps: (difference: Double, count: Int)?) -> GasPriceQuote? {
        guard v.kind == .gas else { return nil }
        let typed = (v.pricePerGallon ?? 0) > 0 ? v.pricePerGallon : nil
        if !v.usesAreaPrice, let typed { return GasPriceQuote(price: typed, source: .manual) }
        guard let area else { return typed.map { GasPriceQuote(price: $0, source: .manual) } }
        if let f = fillUps, f.count > 0 {
            return GasPriceQuote(price: area.price + f.difference, source: .fillUps(area, difference: f.difference, count: f.count))
        }
        return GasPriceQuote(price: area.price, source: .area(area))
    }

    public var area: AreaPrice? {
        switch source { case .manual: return nil; case .area(let a), .fillUps(let a, _, _): return a }
    }

    /// "Boston average, Dec 21", "Boston average +$0.12 from your fill-ups, Dec 21", "your price";
    /// "(over 3 weeks old)" when it is.
    public func text(now: Date) -> String {
        let base: String
        switch source {
        case .manual: return "your price"
        case .area(let a): base = a.label
        case .fillUps(let a, let d, _):
            base = "\(a.label) \(d >= 0 ? "+" : "−")\(TripCost.money(abs(d))) from your fill-ups"
        }
        let a = area!
        return "\(base), \(a.dateText)\(a.isOld(now: now) ? " (over 3 weeks old)" : "")"
    }
}

extension VehicleCost {
    /// "Use area price": on by default until a price is typed. Gas cars only.
    public var usesAreaPrice: Bool {
        kind == .gas && (useAreaPrice ?? !((pricePerGallon ?? 0) > 0))
    }

    /// The car with the trip's price filled in (what costs are worked out with). With no quote and the area
    /// price and no typed price, the price is missing (the card says to add one).
    public func priced(_ q: GasPriceQuote?) -> VehicleCost {
        guard kind == .gas else { return self }
        var v = self
        v.pricePerGallon = q?.price
        return v
    }
}
