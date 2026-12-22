import Foundation

public struct LaneInfo: Sendable, Equatable {
    /// OSM indications for this lane, e.g. ["through", "right"]. ["none"] when unmarked.
    public var indications: [String]
    public var recommended: Bool
    public init(indications: [String], recommended: Bool) { self.indications = indications; self.recommended = recommended }
}

public struct LaneGuidance: Sendable, Equatable {
    /// Lanes left to right, as a driver sees them.
    public var lanes: [LaneInfo]
    public var sourceSegmentId: Int64
    public init(lanes: [LaneInfo], sourceSegmentId: Int64) { self.lanes = lanes; self.sourceSegmentId = sourceSegmentId }
}

/// Lane guidance from OSM turn:lanes. Returns nil whenever data is missing or doesn't
/// fit the maneuver: no data means no lane UI, never a guess.
public enum LaneAdvisor {

    public static func parse(_ turnLanes: String) -> [[String]] {
        turnLanes.split(separator: "|", omittingEmptySubsequences: false).map { lane in
            let parts = lane.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            return parts.isEmpty ? ["none"] : parts
        }
    }

    /// Lane indications that are valid for a maneuver; nil means "don't advise" for this kind.
    public static func acceptable(for kind: ManeuverKind) -> Set<String>? {
        switch kind {
        case .turnLeft: return ["left", "sharp_left"]
        case .sharpLeft: return ["sharp_left", "left"]
        case .slightLeft: return ["slight_left", "left"]
        case .turnRight: return ["right", "sharp_right"]
        case .sharpRight: return ["sharp_right", "right"]
        case .slightRight: return ["slight_right", "right"]
        case .uTurn: return ["reverse", "left"]
        case .keepLeft, .exitLeft: return ["slight_left", "left"]
        case .keepRight, .exitRight: return ["slight_right", "right"]
        case .continueStraight: return ["through"]
        case .exit, .merge, .roundabout, .arrive, .depart, .unknown: return nil
        }
    }

    /// - Parameters:
    ///   - matches: output of MapMatcher for the route.
    ///   - maneuverDistance: where the maneuver happens along the route.
    ///   - kind: the maneuver.
    ///   - nextKind / nextDistance: the following maneuver, if within `chainDistance`.
    public static func guidance(matches: [MatchedSample?], maneuverDistance: Double, kind: ManeuverKind,
                                nextKind: ManeuverKind? = nil, nextDistance: Double? = nil,
                                lookback: Double = 150, chainDistance: Double = 300) -> LaneGuidance? {
        guard let ok = acceptable(for: kind) else { return nil }
        // Latest matched segment before the maneuver (within lookback) that carries lane data.
        let window = matches.compactMap { $0 }.filter {
            $0.distanceAlong <= maneuverDistance - 3 && $0.distanceAlong >= maneuverDistance - lookback
        }
        guard let src = window.reversed().first(where: { $0.segment.turnLanes(forward: $0.forward) != nil }),
              let raw = src.segment.turnLanes(forward: src.forward) else { return nil }
        let lanes = parse(raw)
        var rec = lanes.map { !ok.isDisjoint(with: $0) }
        guard rec.contains(true) else { return nil }   // data doesn't fit the maneuver: stay silent

        if let nk = nextKind, let nd = nextDistance, nd - maneuverDistance <= chainDistance, let side = nk.side {
            // Prefer lanes that also set the driver up for the next maneuver: for a following
            // left, the leftmost half of the valid lanes; for a following right, the rightmost half.
            let valid = rec.indices.filter { rec[$0] }
            if valid.count > 1 {
                let keep = max(1, valid.count / 2)
                let chosen = side == .left ? Array(valid.prefix(keep)) : Array(valid.suffix(keep))
                rec = rec.indices.map { chosen.contains($0) }
            }
        }
        return LaneGuidance(lanes: zip(lanes, rec).map { LaneInfo(indications: $0, recommended: $1) },
                            sourceSegmentId: src.segment.id)
    }
}
