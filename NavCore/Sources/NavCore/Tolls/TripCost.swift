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

    public init() {}

    /// True once there's enough to price a trip.
    public var isComplete: Bool {
        switch kind {
        case .gas: return (mpg ?? 0) > 0 || ((mpgCity ?? 0) > 0 && (mpgHighway ?? 0) > 0) ? (pricePerGallon ?? 0) > 0 : false
        case .electric: return (milesPerKWh ?? 0) > 0 && (pricePerKWh ?? 0) > 0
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
    public var knownTotal: Double { (tolls.amount ?? 0) + (energy ?? 0) }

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
        let lead = isFloor ? "At least" : "About"
        return "\(lead) \(Self.money(knownTotal)): \(tollPart) + \(Self.money(energy)) \(energyWord)"
    }

    /// Plain-words comparison of this route against another: "Saves $4.10, 12 min longer".
    /// nil when either cost is incomplete in a way that makes the comparison unsafe.
    public func compared(to other: TripCost, seconds: Double, otherSeconds: Double) -> String? {
        guard !isFloor, !other.isFloor else { return nil }
        let diff = other.knownTotal - knownTotal
        let minutes = Int(((seconds - otherSeconds) / 60).rounded())
        let time: String
        if minutes > 0 { time = "\(minutes) min longer" } else if minutes < 0 { time = "\(-minutes) min faster" } else { time = "about the same time" }
        if abs(diff) < 0.005 { return "Same cost, \(time)" }
        return diff > 0 ? "Saves \(Self.money(diff)), \(time)" : "Costs \(Self.money(-diff)) more, \(time)"
    }

    /// Out and back, each direction priced on its own route (some tolls charge one way only).
    public static func roundTrip(_ out: TripCost, _ back: TripCost) -> TripCost {
        let items = out.tolls.items + back.tolls.items
        let known = items.compactMap(\.price).reduce(0, +)
        let status: TollStatus
        switch (out.tolls.status, back.tolls.status) {
        case (.none, .none): status = .none
        case (.unknown, _), (_, .unknown):
            status = known > 0 ? .atLeast(known) : .unknown
        case (.atLeast, _), (_, .atLeast): status = .atLeast(known)
        case (.about, _), (_, .about): status = .about(known)
        default: status = .exact(known)
        }
        let tolls = TollEstimate(items: items, status: status, notIncluded: Array(Set(out.tolls.notIncluded + back.tolls.notIncluded)).sorted(),
                                 stale: Array(Set(out.tolls.stale + back.tolls.stale)).sorted(),
                                 mapKitDisagrees: out.tolls.mapKitDisagrees || back.tolls.mapKitDisagrees)
        let energy = out.energy.flatMap { a in back.energy.map { a + $0 } }
        return TripCost(tolls: tolls, energy: energy, energyWord: out.energyWord)
    }
}
