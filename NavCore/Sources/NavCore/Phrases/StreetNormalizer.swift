import Foundation

/// Converts street names and road refs into one canonical spoken form, used both as the
/// voice-pack lookup key and as the text the voice model renders. MapKit ("Massachusetts Ave")
/// and OpenStreetMap ("Massachusetts Avenue") must produce the same key.
public enum StreetNormalizer {

    static let suffixes: [String: String] = [
        "st": "street", "str": "street", "ave": "avenue", "av": "avenue", "rd": "road", "blvd": "boulevard",
        "dr": "drive", "ln": "lane", "ct": "court", "pl": "place", "pkwy": "parkway", "pky": "parkway",
        "hwy": "highway", "sq": "square", "ter": "terrace", "terr": "terrace", "cir": "circle",
        "expy": "expressway", "expwy": "expressway", "fwy": "freeway", "tpke": "turnpike", "tpk": "turnpike",
        "trl": "trail", "wy": "way", "hts": "heights", "xing": "crossing", "aly": "alley", "brg": "bridge",
        "ext": "extension", "cres": "crescent", "pt": "point", "mt": "mount", "ft": "fort",
    ]
    static let compass: [String: String] = [
        "n": "north", "s": "south", "e": "east", "w": "west",
        "ne": "northeast", "nw": "northwest", "se": "southeast", "sw": "southwest",
        "nb": "north", "sb": "south", "eb": "east", "wb": "west",
    ]

    /// Canonical lowercase spoken form, e.g. "I-93 N" -> "interstate 93 north",
    /// "Massachusetts Ave" -> "massachusetts avenue", "St Paul St" -> "saint paul street".
    public static func normalize(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        // Multiple refs separated by ";" or "/" — keep the first.
        if let cut = s.firstIndex(where: { $0 == ";" || $0 == "/" }) { s = String(s[..<cut]) }
        s = s.replacingOccurrences(of: "&", with: " and ")

        if let ref = normalizeRef(s) { return ref }

        // Strip punctuation except apostrophes inside words and hyphens.
        let cleaned = s.lowercased().map { c -> Character in
            (c.isLetter || c.isNumber || c == "'" || c == "-" || c == " ") ? c : " "
        }
        var words = String(cleaned).split(separator: " ").map(String.init)
        for i in words.indices {
            let w = words[i]
            // Leading "St" is "Saint" ("St Paul St"); anywhere else it is "Street".
            if w == "st" && i == 0 && words.count > 1 { words[i] = "saint"; continue }
            if let full = suffixes[w] { words[i] = full; continue }
            // Compass words: only as first or last word ("N Main St", "Main St W").
            if let full = compass[w], i == 0 || i == words.count - 1 { words[i] = full }
        }
        return words.joined(separator: " ")
    }

    /// Road references: Interstates, US routes, state routes.
    static func normalizeRef(_ s: String) -> String? {
        let pattern = #"^(?i)(?:(N|S|E|W|North|South|East|West)\.?\s+)?(I|IH|Interstate|US|U\.S\.|SR|MA|IL|Mass|Route|Rte|Rt|State Route|State Highway)[\s-]*(\d{1,4}[A-Za-z]?)(?:\s+(N|S|E|W|North|South|East|West|NB|SB|EB|WB))?\s*(?:\((?:.*)\))?$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func g(_ i: Int) -> String? {
            guard let r = Range(m.range(at: i), in: s) else { return nil }
            return String(s[r])
        }
        guard let prefix = g(2)?.lowercased(), let num = g(3)?.lowercased() else { return nil }
        let kind: String
        switch prefix {
        case "i", "ih", "interstate": kind = "interstate"
        case "us", "u.s.": kind = "u.s."
        default: kind = "route"
        }
        var out = "\(kind) \(num)"
        if let lead = g(1)?.lowercased() { out = (compass[lead] ?? lead) + " " + out }
        if let d = g(4)?.lowercased() { out += " " + (compass[d] ?? d) }
        return out
    }
}
