import Foundation

/// The driver's tank, estimated: set by "Filled up" or "Set level", then reduced by the miles driven with the app.
/// Always an estimate ("about"). With no tank size or MPG it is not set up, and nothing ever warns about fuel.
public struct FuelLevel: Codable, Sendable, Equatable {
    public var tankGallons: Double?
    /// Gallons in the tank when last set.
    public var gallonsAtSet: Double?
    public var setAt: Date?
    /// Miles driven with the app since then.
    public var milesSinceSet: Double = 0

    public init() {}

    public var isSetUp: Bool { (tankGallons ?? 0) > 0 && gallonsAtSet != nil && setAt != nil }

    public mutating func filledUp(now: Date) {
        guard let t = tankGallons, t > 0 else { return }
        gallonsAtSet = t; setAt = now; milesSinceSet = 0
    }

    /// `fraction` of a full tank (0...1), from the fuel gauge.
    public mutating func setLevel(_ fraction: Double, now: Date) {
        guard let t = tankGallons, t > 0 else { return }
        gallonsAtSet = t * min(max(fraction, 0), 1); setAt = now; milesSinceSet = 0
    }

    public mutating func drove(miles: Double) {
        guard miles > 0, miles < 2_000 else { return }   // ignore impossible jumps
        milesSinceSet += miles
    }

    /// Gallons left, about. nil when not set up or MPG unknown.
    public func gallons(mpg: Double?) -> Double? {
        guard isSetUp, let g = gallonsAtSet, let mpg, mpg > 0 else { return nil }
        return max(0, g - milesSinceSet / mpg)
    }

    public func fraction(mpg: Double?) -> Double? {
        guard let g = gallons(mpg: mpg), let t = tankGallons, t > 0 else { return nil }
        return g / t
    }

    public func rangeMiles(mpg: Double?) -> Double? {
        guard let g = gallons(mpg: mpg), let mpg else { return nil }
        return g * mpg
    }

    /// Ask the driver to confirm the level: 2 weeks or 300 miles since it was set.
    public func needsConfirm(now: Date) -> Bool {
        guard isSetUp, let setAt else { return false }
        return now.timeIntervalSince(setAt) >= 14 * 86_400 || milesSinceSet >= 300
    }
}

extension VehicleCost {
    /// One MPG for fuel range: the single number, or the average of city and highway.
    public var rangeMPG: Double? {
        guard kind == .gas else { return nil }
        if let mpg, mpg > 0 { return mpg }
        if let c = mpgCity, let h = mpgHighway, c > 0, h > 0 { return (c + h) / 2 }
        return mpgCity ?? mpgHighway
    }
}
