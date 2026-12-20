import Foundation

/// What a shared trip reports when navigation ends: arrived, or ended early at/near some place.
public enum TripEnd {
    public enum Outcome: String, Sendable { case arrived, ended }

    public static let arrivalRadius = 75.0
    public static let placeRadius = 50.0
    /// About 10 mph, in m/s. Above this the car was still passing by, so the place is only "near".
    public static let movingSpeed = 10 * Geo.metersPerMile / 3600

    /// `destinations` holds the destination's map pin and the end of the route. They can be far apart
    /// for a big place such as a campus or mall, and being close to either counts as arriving.
    public static func outcome(guidanceArrived: Bool, last: Coordinate?, destinations: [Coordinate]) -> Outcome {
        if guidanceArrived { return .arrived }
        guard let last else { return .ended }
        return destinations.contains { Geo.distance(last, $0) <= arrivalRadius } ? .arrived : .ended
    }

    /// "at Joe's Diner" or "near Joe's Diner"; nil when the place is unknown. Speed is in m/s.
    public static func label(place: String?, speed: Double?) -> String? {
        guard let place = trimmed(place) else { return nil }
        return ((speed ?? 0) > movingSpeed ? "near " : "at ") + place
    }

    public static func closestPlace(_ places: [(name: String?, coordinate: Coordinate)], to here: Coordinate) -> String? {
        var best: (name: String, distance: Double)?
        for p in places {
            guard let name = trimmed(p.name) else { continue }
            let d = Geo.distance(here, p.coordinate)
            if d <= placeRadius && d < best?.distance ?? .infinity { best = (name, d) }
        }
        return best?.name
    }

    /// "12 Main Street, Boston". Adds the city only if `street` doesn't already include it.
    public static func shortAddress(street: String?, city: String?) -> String? {
        guard let street = trimmed(street) else { return nil }
        guard let city = trimmed(city) else { return street }
        let parts = street.components(separatedBy: ",").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.contains { $0 == city || $0.hasPrefix(city + " ") } ? street : "\(street), \(city)"
    }

    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
