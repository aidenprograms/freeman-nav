import Foundation

/// Spoken distance tiers. US units only.
public enum DistanceTier: String, Sendable, Codable, CaseIterable, Comparable {
    case twoMiles, oneMile, halfMile, quarterMile, ft1000, ft500, ft300, now

    public var meters: Double {
        switch self {
        case .twoMiles: return 2 * Geo.metersPerMile
        case .oneMile: return Geo.metersPerMile
        case .halfMile: return Geo.metersPerMile / 2
        case .quarterMile: return Geo.metersPerMile / 4
        case .ft1000: return 1000 * Geo.metersPerFoot
        case .ft500: return 500 * Geo.metersPerFoot
        case .ft300: return 300 * Geo.metersPerFoot
        case .now: return 0
        }
    }

    public var text: String {
        switch self {
        case .twoMiles: return "In 2 miles"
        case .oneMile: return "In 1 mile"
        case .halfMile: return "In a half mile"
        case .quarterMile: return "In a quarter mile"
        case .ft1000: return "In 1,000 feet"
        case .ft500: return "In 500 feet"
        case .ft300: return "In 300 feet"
        case .now: return ""
        }
    }

    public static func < (a: DistanceTier, b: DistanceTier) -> Bool { a.meters < b.meters }
}

/// One playable unit. `key` is the voice-pack manifest key.
public enum PhraseToken: Sendable, Equatable, Hashable, Codable {
    case distance(DistanceTier)
    case maneuver(String)      // e.g. "turn_left", "take_exit", "roundabout_exit_2"
    case connector(String)     // "onto", "toward", "then"
    case street(String)        // normalized street key
    /// A place turned into, e.g. "into the parking lot". Always said by the iPhone voice; not a recorded phrase.
    case place(String)
    case number(Int)
    case letter(String)        // "A"..."F"
    case system(String)        // "starting_route", "rerouting", "arrived", ...

    public var key: String {
        switch self {
        case .distance(let d): return "dist.\(d.rawValue)"
        case .maneuver(let m): return "man.\(m)"
        case .connector(let c): return "conn.\(c)"
        case .street(let s): return "street:\(s)"
        case .place(let s): return "place:\(s)"
        case .number(let n): return "num.\(n)"
        case .letter(let l): return "letter.\(l.uppercased())"
        case .system(let s): return "sys.\(s)"
        }
    }

    /// Text for display and for the system-voice fallback.
    public var text: String {
        switch self {
        case .distance(let d): return d.text
        case .maneuver(let m): return PhraseBank.maneuverText[m] ?? m.replacingOccurrences(of: "_", with: " ")
        case .connector(let c): return c
        case .street(let s): return StreetNormalizer.displayCase(s)
        case .place(let s): return s
        case .number(let n): return String(n)
        case .letter(let l): return l.uppercased()
        case .system(let s): return PhraseBank.systemText[s] ?? s
        }
    }
}

extension StreetNormalizer {
    /// "massachusetts avenue" -> "Massachusetts Avenue", "interstate 93 north" -> "Interstate 93 North".
    public static func displayCase(_ s: String) -> String {
        s.split(separator: " ").map { w in
            if w == "u.s." { return "U.S." }
            return w.first?.isNumber == true ? String(w).uppercased() : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}

/// The fixed lines the voice pack must contain. Phase 6 generates voice/phrases.yaml from this.
public enum PhraseBank {
    public static let maneuverText: [String: String] = [
        "turn_left": "turn left", "turn_right": "turn right",
        "slight_left": "bear left", "slight_right": "bear right",
        "sharp_left": "make a sharp left", "sharp_right": "make a sharp right",
        "make_a_u_turn": "make a U-turn",
        "keep_left": "keep left", "keep_right": "keep right",
        "take_exit": "take exit", "take_the_exit": "take the exit",
        "take_the_exit_on_the_left": "take the exit on the left", "take_the_exit_on_the_right": "take the exit on the right",
        "merge": "merge", "continue": "continue",
        "roundabout_exit_1": "at the roundabout, take the first exit",
        "roundabout_exit_2": "at the roundabout, take the second exit",
        "roundabout_exit_3": "at the roundabout, take the third exit",
        "roundabout_exit_4": "at the roundabout, take the fourth exit",
        "roundabout_exit_5": "at the roundabout, take the fifth exit",
        "roundabout_enter": "enter the roundabout",
    ]
    public static let systemText: [String: String] = [
        "starting_route": "Starting route.",
        "rerouting": "Rerouting.",
        "arrived": "You have arrived.",
        "destination_on_left": "Your destination is on the left.",
        "destination_on_right": "Your destination is on the right.",
        "gps_lost": "GPS signal lost.",
        "resuming": "Resuming guidance.",
    ]
    public static let connectors = ["onto", "toward", "then"]
    public static let letters = ["A", "B", "C", "D", "E", "F"]
    public static let numberRange = 1...200

    /// Every fixed (non-street) token the app can emit.
    public static var allFixedTokens: [PhraseToken] {
        var t: [PhraseToken] = DistanceTier.allCases.filter { $0 != .now }.map { .distance($0) }
        t += maneuverText.keys.sorted().map { .maneuver($0) }
        t += connectors.map { .connector($0) }
        t += numberRange.map { .number($0) }
        t += letters.map { .letter($0) }
        t += systemText.keys.sorted().map { .system($0) }
        return t
    }
}

public struct Utterance: Sendable, Equatable {
    public var tokens: [PhraseToken]
    public var text: String {
        var parts: [String] = []
        for tok in tokens {
            let s = tok.text
            if s.isEmpty { continue }
            if case .number = tok, let last = parts.last, last.hasSuffix("exit") { parts[parts.count - 1] = last + " " + s; continue }
            if case .letter = tok, !parts.isEmpty { parts[parts.count - 1] += s; continue }
            parts.append(s)
        }
        var joined = parts.joined(separator: " ")
        if let d = tokens.first, case .distance(let tier) = d, tier != .now {
            joined = joined.replacingOccurrences(of: tier.text + " ", with: tier.text + ", ")
        }
        joined = joined.replacingOccurrences(of: " then ", with: ", then ")
        guard let f = joined.first else { return "" }
        let sentence = f.uppercased() + joined.dropFirst()
        return sentence.hasSuffix(".") ? sentence : sentence + "."
    }
}

/// Builds the token sequence for an announcement.
public enum PhraseComposer {

    public static func maneuverTokens(_ m: Maneuver, includeStreet: Bool = true) -> [PhraseToken] {
        var out: [PhraseToken] = []
        switch m.kind {
        case .turnLeft: out.append(.maneuver("turn_left"))
        case .turnRight: out.append(.maneuver("turn_right"))
        case .slightLeft: out.append(.maneuver("slight_left"))
        case .slightRight: out.append(.maneuver("slight_right"))
        case .sharpLeft: out.append(.maneuver("sharp_left"))
        case .sharpRight: out.append(.maneuver("sharp_right"))
        case .uTurn: out.append(.maneuver("make_a_u_turn"))
        case .keepLeft: out.append(.maneuver("keep_left"))
        case .keepRight: out.append(.maneuver("keep_right"))
        case .exit, .exitLeft, .exitRight:
            if let n = m.exitNumber, let (num, letter) = splitExit(n) {
                out.append(.maneuver("take_exit")); out.append(.number(num))
                if let l = letter { out.append(.letter(l)) }
            } else if m.kind == .exitLeft {
                out.append(.maneuver("take_the_exit_on_the_left"))
            } else if m.kind == .exitRight {
                out.append(.maneuver("take_the_exit_on_the_right"))
            } else {
                out.append(.maneuver("take_the_exit"))
            }
        case .merge: out.append(.maneuver("merge"))
        case .roundabout:
            if let e = m.roundaboutExit, (1...5).contains(e) { out.append(.maneuver("roundabout_exit_\(e)")) }
            else { out.append(.maneuver("roundabout_enter")) }
        case .continueStraight: out.append(.maneuver("continue"))
        case .arrive:
            switch m.arrivalSide {
            case .left?: out.append(.system("destination_on_left"))
            case .right?: out.append(.system("destination_on_right"))
            case nil: out.append(.system("arrived"))
            }
            return out
        case .depart, .unknown:
            return out
        }
        guard includeStreet else { return out }
        if let s = m.street.map(StreetNormalizer.normalize), !s.isEmpty {
            out.append(.connector("onto")); out.append(.street(s))
        } else if let place = m.into, !place.isEmpty {
            out.append(.place("into " + place))
        } else if let tw = m.toward.map(StreetNormalizer.normalize), !tw.isEmpty, m.kind.isExitLike || m.kind == .keepLeft || m.kind == .keepRight {
            out.append(.connector("toward")); out.append(.street(tw))
        }
        return out
    }

    public static func utterance(distance: DistanceTier?, maneuver: Maneuver, then next: Maneuver? = nil) -> Utterance {
        var t: [PhraseToken] = []
        if let d = distance, d != .now, maneuver.kind != .arrive { t.append(.distance(d)) }
        t += maneuverTokens(maneuver)
        if let n = next, n.kind != .arrive, n.kind != .depart, n.kind != .unknown {
            t.append(.connector("then"))
            t += maneuverTokens(n, includeStreet: false)
        }
        return Utterance(tokens: t)
    }

    /// The short prompt at the turn itself: just the maneuver ("Turn left.", "Take exit 26.").
    public static func turnNow(_ m: Maneuver) -> Utterance {
        Utterance(tokens: maneuverTokens(m, includeStreet: false))
    }

    static func splitExit(_ s: String) -> (Int, String?)? {
        let digits = s.prefix { $0.isNumber }
        guard let n = Int(digits), PhraseBank.numberRange.contains(n) else { return nil }
        let rest = s.dropFirst(digits.count).uppercased()
        if rest.isEmpty { return (n, nil) }
        if rest.count == 1, PhraseBank.letters.contains(String(rest)) { return (n, String(rest)) }
        return nil
    }
}

extension ManeuverKind {
    var isExitLike: Bool { self == .exit || self == .exitLeft || self == .exitRight }
}

/// Estimates how long an utterance takes to speak. The voice pack replaces this with real
/// clip durations in Phase 6.
public protocol ClipDurationEstimating: Sendable {
    func duration(of u: Utterance) -> Double
}

public struct DefaultDurationEstimator: ClipDurationEstimating {
    /// Seconds per word; Freeman-style narration is slow, but clips are sped up 12%.
    public var secondsPerWord: Double
    public init(secondsPerWord: Double = 0.42) { self.secondsPerWord = secondsPerWord }
    public func duration(of u: Utterance) -> Double {
        let words = u.text.split(whereSeparator: { $0 == " " || $0 == "," }).count
        return 0.4 + Double(words) * secondsPerWord
    }
}
