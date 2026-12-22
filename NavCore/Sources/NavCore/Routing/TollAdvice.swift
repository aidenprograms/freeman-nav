import Foundation

/// One route as the toll comparison sees it.
public struct RouteSummary: Sendable, Equatable {
    public var seconds: Double
    public var hasTolls: Bool
    public init(seconds: Double, hasTolls: Bool) {
        self.seconds = seconds
        self.hasTolls = hasTolls
    }
}

/// Compares the fastest route with the fastest toll-free one.
public enum TollAdvice: Sendable, Equatable {
    /// The fastest route has no tolls, so there's nothing to choose.
    case fastestHasNoTolls
    /// A toll-free route exists and takes this many more minutes (0 = about the same).
    case tollFreeCosts(minutes: Int)
    /// Every route found has tolls, even when asking to avoid them.
    case noTollFreeRoute
    /// A request failed, so no comparison can be made.
    case unknown

    /// - Parameters:
    ///   - fastest: routes found without a toll preference (nil if that request failed).
    ///   - avoiding: routes found when asking to avoid tolls (nil if that request failed).
    public static func compare(fastest: [RouteSummary]?, avoiding: [RouteSummary]?) -> TollAdvice {
        guard let best = fastest?.min(by: { $0.seconds < $1.seconds }) else { return .unknown }
        if !best.hasTolls { return .fastestHasNoTolls }
        let free = ((avoiding ?? []) + (fastest ?? [])).filter { !$0.hasTolls }.min(by: { $0.seconds < $1.seconds })
        guard let free else { return avoiding == nil ? .unknown : .noTollFreeRoute }
        return .tollFreeCosts(minutes: max(0, Int(((free.seconds - best.seconds) / 60).rounded())))
    }

    /// One line for the route card. `avoiding` is the trip's Avoid Tolls switch.
    public func message(avoiding: Bool) -> String? {
        switch self {
        case .fastestHasNoTolls:
            return "The fastest route has no tolls."
        case .tollFreeCosts(let m):
            if avoiding { return m == 0 ? "No tolls, about the same time as the fastest route." : "No tolls, \(m) min slower than the fastest route." }
            return m == 0 ? "A toll-free route takes about the same time." : "Avoiding tolls adds \(m) min."
        case .noTollFreeRoute:
            return avoiding ? "No toll-free route found. This route has tolls." : "Every route here has tolls."
        case .unknown:
            return nil
        }
    }

    /// True when the message is a warning (the driver asked to avoid tolls and can't).
    public func isWarning(avoiding: Bool) -> Bool { avoiding && self == .noTollFreeRoute }

    /// Which routes to show. Avoiding tolls: the toll-free ones, fastest first; if there are none,
    /// the avoid-tolls results as they came (the card warns). Otherwise the normal results.
    /// Returns (fromAvoidingList, index) pairs.
    public static func routesToShow(avoidTolls: Bool, fastest: [RouteSummary], avoiding: [RouteSummary]) -> [(fromAvoiding: Bool, index: Int)] {
        guard avoidTolls else { return fastest.indices.map { (false, $0) } }
        var free = avoiding.indices.filter { !avoiding[$0].hasTolls }.map { (fromAvoiding: true, index: $0, s: avoiding[$0].seconds) }
        // A toll-free route that only the normal request found also counts, unless it's a duplicate time.
        for i in fastest.indices where !fastest[i].hasTolls && !free.contains(where: { abs($0.s - fastest[i].seconds) < 1 }) {
            free.append((false, i, fastest[i].seconds))
        }
        if free.isEmpty { return avoiding.indices.map { (true, $0) } }
        return free.sorted { $0.s < $1.s }.map { ($0.fromAvoiding, $0.index) }
    }
}
