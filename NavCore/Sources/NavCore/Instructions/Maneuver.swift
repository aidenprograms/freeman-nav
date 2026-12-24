import Foundation

public enum Side: String, Sendable, Codable, Equatable { case left, right }

public enum ManeuverKind: String, Sendable, Codable, Equatable, CaseIterable {
    case depart
    case continueStraight
    case turnLeft, turnRight
    case slightLeft, slightRight
    case sharpLeft, sharpRight
    case uTurn
    case keepLeft, keepRight
    case exit            // side unknown
    case exitLeft, exitRight
    case merge
    case roundabout
    case arrive
    case unknown

    /// Which way the maneuver goes, if it has a side.
    public var side: Side? {
        switch self {
        case .turnLeft, .slightLeft, .sharpLeft, .keepLeft, .exitLeft: return .left
        case .turnRight, .slightRight, .sharpRight, .keepRight, .exitRight: return .right
        default: return nil
        }
    }

    /// The same maneuver mirrored to the other side (used when geometry overrules the text).
    public var mirrored: ManeuverKind {
        switch self {
        case .turnLeft: return .turnRight
        case .turnRight: return .turnLeft
        case .slightLeft: return .slightRight
        case .slightRight: return .slightLeft
        case .sharpLeft: return .sharpRight
        case .sharpRight: return .sharpLeft
        case .keepLeft: return .keepRight
        case .keepRight: return .keepLeft
        case .exitLeft: return .exitRight
        case .exitRight: return .exitLeft
        default: return self
        }
    }
}

public struct Maneuver: Sendable, Codable, Equatable {
    public var kind: ManeuverKind
    /// Street being turned onto (raw, as MapKit wrote it). Use StreetNormalizer for speech.
    public var street: String?
    /// "toward X" destination text, if any.
    public var toward: String?
    /// Highway exit number such as "26" or "12A".
    public var exitNumber: String?
    /// 1-based roundabout exit.
    public var roundaboutExit: Int?
    /// For .arrive: which side the destination is on.
    public var arrivalSide: Side?
    /// A place turned into rather than a street, e.g. "the parking lot" ("Turn left into the parking lot").
    public var into: String?

    public init(kind: ManeuverKind, street: String? = nil, toward: String? = nil, exitNumber: String? = nil,
                roundaboutExit: Int? = nil, arrivalSide: Side? = nil) {
        self.kind = kind; self.street = street; self.toward = toward
        self.exitNumber = exitNumber; self.roundaboutExit = roundaboutExit; self.arrivalSide = arrivalSide
    }
}
