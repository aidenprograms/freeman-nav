import Foundation

/// Turns MapKit's English instruction sentences into a structured Maneuver.
///
/// MapKit (`MKRoute.Step.instructions`) gives only free text. The parser reads the text, then
/// cross-checks the turn direction against the route geometry. When the text and the geometry
/// disagree about left vs. right on a real turn, geometry wins and the disagreement is flagged
/// so the app can log it (Phase 4 debug log -> new test fixtures).
public enum InstructionParser {

    public struct Result: Sendable, Equatable {
        public var maneuver: Maneuver
        /// True when the text was not understood and the kind came from the turn angle.
        public var usedAngleFallback: Bool
        /// True when the text said one side and the geometry clearly said the other.
        public var sideDisagreement: Bool
    }

    /// - Parameters:
    ///   - text: MapKit instruction text (English).
    ///   - turnAngle: signed degrees from incoming to outgoing bearing (positive = right), or nil.
    ///   - isFirst / isLast: position of the step in the route.
    public static func parse(_ text: String, turnAngle: Double? = nil, isFirst: Bool = false, isLast: Bool = false) -> Result {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = raw.lowercased()
        var m = Maneuver(kind: .unknown)

        // Street / toward extraction works on the original casing.
        m.street = extractStreet(raw)
        m.toward = capture(raw, #"(?i)\btowards?\s+(.+?)\s*[.]?$"#)
        if m.street == nil { m.into = capture(raw, #"(?i)^(?:turn|keep|bear|slight|sharp|make a)\s+(?:sharp\s+)?(?:left|right)\s+into\s+(.+?)\s*[.]?$"#).map { $0.lowercased() } }

        if isFirst && t.isEmpty {
            m.kind = .depart
        } else if t.contains("destination") || t.hasPrefix("arrive") || t.contains("you have arrived") {
            m.kind = .arrive
            if t.range(of: #"\b(on|to) (the |your )?left\b"#, options: .regularExpression) != nil { m.arrivalSide = .left }
            if t.range(of: #"\b(on|to) (the |your )?right\b"#, options: .regularExpression) != nil { m.arrivalSide = .right }
            m.street = nil; m.toward = nil
        } else if t.range(of: #"u-?\s?turn"#, options: .regularExpression) != nil {
            m.kind = .uTurn
        } else if t.contains("roundabout") || t.contains("traffic circle") || t.contains("rotary") {
            m.kind = .roundabout
            m.roundaboutExit = ordinal(in: t)
        } else if let n = capture(raw, #"(?i)\bexits?\s+(\d{1,3}\s?[A-Za-z]?)\b"#) {
            m.kind = sideOf(t).map { $0 == .left ? .exitLeft : .exitRight } ?? .exit
            m.exitNumber = n.replacingOccurrences(of: " ", with: "").uppercased()
        } else if t.range(of: #"\b(take|use) the (left |right )?(exit|ramp)\b|\bexit (left|right)\b|^take the ramp"#,
                          options: .regularExpression) != nil {
            m.kind = sideOf(t).map { $0 == .left ? .exitLeft : .exitRight } ?? .exit
        } else if t.hasPrefix("merge") {
            m.kind = .merge
        } else if let s = match(t, #"\b(keep|stay) (left|right)\b"#) {
            m.kind = s == .left ? .keepLeft : .keepRight
        } else if let s = match(t, #"\bsharp (left|right)\b"#) {
            m.kind = s == .left ? .sharpLeft : .sharpRight
        } else if let s = match(t, #"\b(slight|bear) (left|right)\b"#) {
            m.kind = s == .left ? .slightLeft : .slightRight
        } else if let s = match(t, #"\b(?:turn|take a) (left|right)\b"#) {   // "Take a left" is Apple's walking wording
            m.kind = s == .left ? .turnLeft : .turnRight
        } else if let s = match(t, #"^(left|right) (onto|on|at|to)\b"#) {
            m.kind = s == .left ? .turnLeft : .turnRight
        } else if t.hasPrefix("head ") || (isFirst && (t.hasPrefix("start") || t.hasPrefix("proceed to the route"))) {
            m.kind = .depart
        } else if t.hasPrefix("continue") || t.hasPrefix("proceed") || t.contains("go straight") || t.hasPrefix("stay on")
                    || t.hasPrefix("walk ") {
            m.kind = .continueStraight
        }

        if isLast && m.kind == .unknown { m.kind = .arrive }

        var usedFallback = false
        var disagreement = false
        if m.kind == .unknown, let a = turnAngle {
            m.kind = kindFromAngle(a)
            usedFallback = true
        } else if let a = turnAngle, let side = m.kind.side, abs(a) >= 35 {
            // Real turn geometry: check the side.
            let geomSide: Side = a > 0 ? .right : .left
            if geomSide != side {
                m.kind = m.kind.mirrored
                disagreement = true
            }
        }
        return Result(maneuver: m, usedAngleFallback: usedFallback, sideDisagreement: disagreement)
    }

    /// Classification from geometry alone. Positive = right.
    public static func kindFromAngle(_ a: Double) -> ManeuverKind {
        let x = abs(a)
        if x < 20 { return .continueStraight }
        if x >= 170 { return .uTurn }
        let right = a > 0
        if x < 45 { return right ? .slightRight : .slightLeft }
        if x < 135 { return right ? .turnRight : .turnLeft }
        return right ? .sharpRight : .sharpLeft
    }

    // MARK: helpers

    static func extractStreet(_ s: String) -> String? {
        let patterns = [
            #"(?i)\bonto\s+(.+?)(?:\s+toward.*)?\s*[.]?$"#,
            #"(?i)\bto stay on\s+(.+?)(?:\s+toward.*)?\s*[.]?$"#,
            #"(?i)^(?:head|continue|proceed)\s+(?:(?:north|south|east|west|northeast|northwest|southeast|southwest)\s+)?on\s+(.+?)(?:\s+toward.*)?\s*[.]?$"#,
            #"(?i)^(?:turn|keep|bear|slight|sharp)\s+(?:left|right)\s+on\s+(.+?)(?:\s+toward.*)?\s*[.]?$"#,
        ]
        for p in patterns {
            if let v = capture(s, p), !v.isEmpty { return v }
        }
        return nil
    }

    static func capture(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r]).trimmingCharacters(in: .whitespaces)
    }

    static func match(_ s: String, _ pattern: String) -> Side? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let whole = (s as NSString).substring(with: m.range)
        if whole.contains("left") { return .left }
        if whole.contains("right") { return .right }
        return nil
    }

    static func sideOf(_ t: String) -> Side? {
        // Only the exit's own side ("left exit", "exit left", "exit on the left"), not "keep left".
        if t.range(of: #"\b(left exit|exit left|exit on the left|left ramp|ramp on the left)\b"#, options: .regularExpression) != nil { return .left }
        if t.range(of: #"\b(right exit|exit right|exit on the right|right ramp|ramp on the right)\b"#, options: .regularExpression) != nil { return .right }
        return nil
    }

    static func ordinal(in t: String) -> Int? {
        let words = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6]
        for (w, n) in words where t.contains("\(w) exit") { return n }
        if let n = capture(t, #"\b(\d)(?:st|nd|rd|th)\s+exit"#) { return Int(n) }
        return nil
    }
}
