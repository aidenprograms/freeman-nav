import Foundation

/// The driver's car, kept on the phone. Gas: one MPG or city + highway. Electric: miles per kWh.
public struct VehicleCost: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case gas, electric }
    public var kind: Kind = .gas
    public var mpg: Double?
    public var mpgCity: Double?
    public var mpgHighway: Double?
    public var pricePerGallon: Double?
    public var milesPerKWh: Double?
    public var pricePerKWh: Double?
    /// When the driver last set the fuel or electricity price.
    public var priceSet: Date?
    /// "Use area price" (gas only). nil = the default: on until a price is typed. See `usesAreaPrice`.
    public var useAreaPrice: Bool?

    public init() {}

    /// True once there's enough to price a trip.
    public var isComplete: Bool {
        switch kind {
        case .gas: return (mpg ?? 0) > 0 || ((mpgCity ?? 0) > 0 && (mpgHighway ?? 0) > 0) ? (pricePerGallon ?? 0) > 0 : false
        case .electric: return (milesPerKWh ?? 0) > 0 && (pricePerKWh ?? 0) > 0
        }
    }

    /// What the car still needs before gas (or charging) can be priced; nil when it's complete.
    public enum Missing: String, Sendable, Equatable {
        case mpgAndPrice, mpg, price, highwayMPG, cityMPG, kwhAndPrice, milesPerKWh, pricePerKWh

        /// The words on the route card.
        public var hint: String {
            switch self {
            case .mpgAndPrice: return "Add your MPG and gas price to see gas cost"
            case .mpg: return "Add your MPG to see gas cost"
            case .price: return "Add your gas price to see gas cost"
            case .highwayMPG: return "Add your highway MPG to see gas cost"
            case .cityMPG: return "Add your city MPG to see gas cost"
            case .kwhAndPrice: return "Add miles per kWh and the price per kWh to see charging cost"
            case .milesPerKWh: return "Add miles per kWh to see charging cost"
            case .pricePerKWh: return "Add the price per kWh to see charging cost"
            }
        }
    }

    public var missing: Missing? {
        func set(_ v: Double?) -> Bool { (v ?? 0) > 0 }
        switch kind {
        case .gas:
            let price = set(pricePerGallon)
            let split = set(mpgCity) || set(mpgHighway)
            if split && !set(mpg) {
                if !set(mpgHighway) { return .highwayMPG }
                if !set(mpgCity) { return .cityMPG }
                return price ? nil : .price
            }
            switch (set(mpg), price) {
            case (true, true): return nil
            case (true, false): return .price
            case (false, true): return .mpg
            case (false, false): return .mpgAndPrice
            }
        case .electric:
            switch (set(milesPerKWh), set(pricePerKWh)) {
            case (true, true): return nil
            case (true, false): return .pricePerKWh
            case (false, true): return .milesPerKWh
            case (false, false): return .kwhAndPrice
            }
        }
    }

    /// The in-app reminder: the price is more than 30 days old.
    public func priceIsOld(now: Date) -> Bool {
        guard let priceSet else { return isComplete }
        return now.timeIntervalSince(priceSet) > 30 * 86_400
    }

    /// Share of the distance driven at highway speed, from the trip's average speed (25 mph = all city, 55 = all highway).
    public static func highwayShare(meters: Double, seconds: Double) -> Double {
        guard meters > 0, seconds > 0 else { return 0 }
        let mph = meters / seconds * 2.236_936
        return min(1, max(0, (mph - 25) / 30))
    }

    /// Fuel or electricity cost for a drive, or nil if the car isn't set up.
    public func cost(meters: Double, seconds: Double) -> Double? {
        guard isComplete else { return nil }
        let miles = meters / 1_609.344
        switch kind {
        case .electric:
            return miles / milesPerKWh! * pricePerKWh!
        case .gas:
            let gallons: Double
            if let c = mpgCity, let h = mpgHighway, c > 0, h > 0 {
                let f = Self.highwayShare(meters: meters, seconds: seconds)
                gallons = miles * f / h + miles * (1 - f) / c
            } else {
                gallons = miles / mpg!
            }
            return gallons * pricePerGallon!
        }
    }

    public var energyWord: String { kind == .electric ? "charging" : "gas" }
}

/// Tolls + fuel for one route.
public struct TripCost: Sendable, Equatable {
    public var tolls: TollEstimate
    /// nil when the car isn't set up (the card offers "Add gas").
    public var energy: Double?
    public var energyWord: String = "gas"

    public init(tolls: TollEstimate, energy: Double?, energyWord: String = "gas") {
        self.tolls = tolls; self.energy = energy; self.energyWord = energyWord
    }

    public static func money(_ v: Double) -> String {
        String(format: "$%.2f", (v * 100).rounded() / 100)
    }

    /// Dollars known for sure (tolls that are priced + energy).
    public var knownTotal: Double { TollEstimate.cents((tolls.amount ?? 0) + (energy ?? 0)) }

    /// True when the total is a floor rather than the whole cost.
    public var isFloor: Bool {
        switch tolls.status {
        case .atLeast, .unknown: return true
        default: return !tolls.notIncluded.isEmpty
        }
    }

    /// "About $18.00: $3.40 tolls + $14.60 gas", "At least $14.60: tolls price unknown + $14.60 gas", "$3.40 tolls".
    public var headline: String {
        let tollPart: String
        switch tolls.status {
        case .none: tollPart = "no tolls"
        case .exact(let v): tollPart = "\(Self.money(v)) tolls"
        case .about(let v): tollPart = "about \(Self.money(v)) tolls"
        case .atLeast(let v): tollPart = "at least \(Self.money(v)) tolls"
        case .unknown: tollPart = "tolls price unknown"
        }
        guard let energy else {
            switch tolls.status {
            case .none: return "No tolls"
            case .unknown: return "Has tolls, price unknown"
            default: return tollPart.prefix(1).uppercased() + tollPart.dropFirst()
            }
        }
        if tolls.status == .none { return "About \(Self.money(energy)) \(energyWord), no tolls" }
        let lead = isFloor ? "At least" : "About"
        return "\(lead) \(Self.money(knownTotal)): \(tollPart) + \(Self.money(energy)) \(energyWord)"
    }

    /// Plain-words comparison of this route against another: "Saves $4.10, 12 min slower".
    /// nil when either cost is incomplete in a way that makes the comparison unsafe.
    public func compared(to other: TripCost, seconds: Double, otherSeconds: Double) -> String? {
        guard !isFloor, !other.isFloor else { return nil }
        let diff = other.knownTotal - knownTotal
        let minutes = Int(((seconds - otherSeconds) / 60).rounded())
        let time: String
        if minutes > 0 { time = "\(minutes) min slower" } else if minutes < 0 { time = "\(-minutes) min faster" } else { time = "about the same time" }
        if abs(diff) < 0.005 { return "Same cost, \(time)" }
        return diff > 0 ? "Saves \(Self.money(diff)), \(time)" : "Costs \(Self.money(-diff)) more, \(time)"
    }

    /// Out and back, each direction priced on its own route (some tolls charge one way only).
    public static func roundTrip(_ out: TripCost, _ back: TripCost) -> TripCost {
        let energy = out.energy.flatMap { a in back.energy.map { a + $0 } }
        return TripCost(tolls: TollEstimate.combine([out.tolls, back.tolls]), energy: energy, energyWord: out.energyWord)
    }
}

extension TollEstimate {
    /// Several pieces of one journey (out and back, or the tolls already passed plus a new route after a reroute).
    /// Unknown anywhere makes the whole an "at least"; nothing unknown is ever counted as $0.
    public static func combine(_ parts: [TollEstimate]) -> TollEstimate {
        let items = parts.flatMap(\.items)
        let known = TollEstimate.cents(items.compactMap(\.price).reduce(0, +))
        func isFloor(_ s: TollStatus) -> Bool { if case .unknown = s { return true }; if case .atLeast = s { return true }; return false }
        func isAbout(_ s: TollStatus) -> Bool { if case .about = s { return true }; return false }
        let statuses = parts.map(\.status)
        let status: TollStatus
        if statuses.allSatisfy({ $0 == .none }) { status = .none }
        else if statuses.contains(where: isFloor) { status = known > 0 ? .atLeast(known) : .unknown }
        else if statuses.contains(where: isAbout) { status = .about(known) }
        else { status = .exact(known) }
        return TollEstimate(items: items, status: status, notIncluded: Array(Set(parts.flatMap(\.notIncluded))).sorted(),
                            stale: Array(Set(parts.flatMap(\.stale))).sorted(), mapKitDisagrees: parts.contains(where: \.mapKitDisagrees))
    }

    /// The tolls already passed at `distanceAlong` meters, and the ones still ahead (after a reroute: what the old
    /// route would still have charged).
    public func split(at distanceAlong: Double) -> (passed: TollEstimate, ahead: TollEstimate) {
        func part(_ items: [TollItem]) -> TollEstimate {
            let known = TollEstimate.cents(items.compactMap(\.price).reduce(0, +))
            let s: TollStatus
            if items.isEmpty { s = .none }
            else if items.contains(where: { $0.price == nil }) { s = known > 0 ? .atLeast(known) : .unknown }
            else if case .about = status { s = .about(known) }
            else { s = .exact(known) }
            return TollEstimate(items: items, status: s, notIncluded: [], stale: stale, mapKitDisagrees: mapKitDisagrees)
        }
        return (part(items.filter { $0.distanceAlong <= distanceAlong }), part(items.filter { $0.distanceAlong > distanceAlong }))
    }
}

/// Distance and time driven on earlier routes of this trip, so gas after a reroute counts
/// the miles already driven plus the new route (not the first route's estimate).
public struct TripOdometer: Sendable, Equatable {
    public private(set) var drivenMeters = 0.0
    public private(set) var drivenSeconds = 0.0

    public init() {}

    /// Before a new route goes in: how far along the old one the car got, and the seconds spent on it.
    public mutating func reroute(passedAlong: Double, elapsed: Double) {
        drivenMeters += max(0, passedAlong)
        drivenSeconds += max(0, elapsed)
    }

    /// Gas for the whole trip: driven so far plus the current route.
    public func energy(vehicle: VehicleCost, routeMeters: Double, routeSeconds: Double) -> Double? {
        vehicle.cost(meters: drivenMeters + routeMeters, seconds: drivenSeconds + routeSeconds)
    }

    /// Gas for what was actually driven (a trip ended early).
    public func drivenEnergy(vehicle: VehicleCost, plusAlong: Double, seconds: Double) -> Double? {
        vehicle.cost(meters: drivenMeters + max(0, plusAlong), seconds: drivenSeconds + max(0, seconds))
    }

    /// Ending by hand this close to the destination counts as a finished trip.
    public static let nearDestination = 400.0
    public static func finished(arrived: Bool, remainingMeters: Double) -> Bool {
        arrived || remainingMeters <= nearDestination
    }
}

/// Work tied to one route (lane matching): a reroute or End makes older results stale.
public struct RouteJobs: Sendable, Equatable {
    private var current = 0
    public init() {}
    /// Starts work for a new route; results must carry this number back.
    public mutating func begin() -> Int { current += 1; return current }
    /// End: no running work is current any more.
    public mutating func cancel() { current += 1 }
    public func isCurrent(_ job: Int) -> Bool { job == current }
}
