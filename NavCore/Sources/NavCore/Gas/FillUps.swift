import Foundation

/// A fill-up the driver told the app about, kept only on the phone (they can delete it). Used only as "how my
/// price compared with that week's area estimate" near the same place. Never mixed with station prices.
public struct FillUp: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var latitude: Double
    public var longitude: Double
    public var grade: FuelGrade
    public var price: Double
    /// The area estimate for that grade and place that week (what the difference is measured from).
    public var estimate: Double

    public init(id: UUID = UUID(), date: Date, latitude: Double, longitude: Double, grade: FuelGrade, price: Double, estimate: Double) {
        self.id = id; self.date = date; self.latitude = latitude; self.longitude = longitude
        self.grade = grade; self.price = price; self.estimate = estimate
    }
}

public enum FillUps {
    /// Fill-ups count within about 15 miles of the trip's start.
    public static let radiusMeters = 15 * Geo.metersPerMile
    /// A fill-up's weight fades from 1 (today) to 0 at 3 months.
    public static let fadeDays = 90.0
    /// Further from the area estimate than this, the app asks "Is that right?".
    public static let confirmShare = 0.25

    /// The weighted difference (paid − estimate) of nearby fill-ups, newest counting most. nil if none count.
    public static func difference(_ fills: [FillUp], latitude: Double, longitude: Double, now: Date) -> (difference: Double, count: Int)? {
        var sum = 0.0, weights = 0.0, n = 0
        let here = Coordinate(lat: latitude, lon: longitude)
        for f in fills {
            let ageDays = now.timeIntervalSince(f.date) / 86_400
            let w = max(0, 1 - max(0, ageDays) / fadeDays)
            guard w > 0, Geo.distance(here, Coordinate(lat: f.latitude, lon: f.longitude)) <= radiusMeters else { continue }
            sum += w * (f.price - f.estimate); weights += w; n += 1
        }
        return weights > 0 ? (sum / weights, n) : nil
    }

    public enum Check: Equatable, Sendable {
        case ok
        /// Not a price per gallon; maybe the driver meant `suggestion`.
        case impossible(suggestion: Double?)
        /// Possible but far from the area estimate: ask before saving.
        case confirm(percent: Int)
    }

    public static func check(price: Double, estimate: Double?) -> Check {
        let range = GasPriceFile.priceRange
        guard range.contains(price) else {
            let tries = price > range.upperBound ? [price / 10, price / 100, price / 1_000] : [price * 10, price * 100]
            let s = tries.map { ($0 * 100).rounded() / 100 }.first { range.contains($0) }
            return .impossible(suggestion: s)
        }
        if let e = estimate, e > 0, abs(price - e) / e > confirmShare {
            return .confirm(percent: Int(((price - e) / e * 100).rounded(.towardZero)))
        }
        return .ok
    }
}
