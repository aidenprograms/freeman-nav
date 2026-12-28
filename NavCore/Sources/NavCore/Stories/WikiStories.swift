import Foundation

/// A square of the map, about 11 km tall (or half that in a crowded city). Wikipedia is asked about the middle of a
/// square, never about the phone's own position.
public struct WikiCell: Hashable, Sendable, Codable {
    /// Hundredths of a degree of the south-west corner; `size` 10 or 5.
    public var lat: Int
    public var lon: Int
    public var size: Int
    public init(lat: Int, lon: Int, size: Int) { self.lat = lat; self.lon = lon; self.size = size }
    public init(containing c: Coordinate, size: Int = 10) {
        self.size = size
        lat = Int((c.lat * 100 / Double(size)).rounded(.down)) * size
        lon = Int((c.lon * 100 / Double(size)).rounded(.down)) * size
    }
    public var center: Coordinate { Coordinate(lat: (Double(lat) + Double(size) / 2) / 100, lon: (Double(lon) + Double(size) / 2) / 100) }
    public var radius: Int { size == 10 ? 7500 : 3800 }
    public var key: String { "\(lat)_\(lon)_\(size)" }
    public var quarters: [WikiCell] {
        guard size == 10 else { return [] }
        return [(0, 0), (0, 5), (5, 0), (5, 5)].map { WikiCell(lat: lat + $0.0, lon: lon + $0.1, size: 5) }
    }

    /// Squares along a route, nearest first.
    public static func along(_ line: Polyline, from: Double = 0, to: Double = .infinity) -> [WikiCell] {
        var out: [WikiCell] = [], d = max(0, from)
        let end = min(line.length, to)
        while d <= end { let c = WikiCell(containing: line.coordinate(at: d)); if !out.contains(c) { out.append(c) }; d += 1500 }
        return out
    }
    /// Where a ride without a route is headed: here, then up to `reach` meters in front.
    public static func ahead(of c: Coordinate, course: Double?, reach: Double) -> [WikiCell] {
        var out = [WikiCell(containing: c)]
        // Close to an edge, the next square matters as much as this one.
        for b in [0.0, 90, 180, 270] { let n = WikiCell(containing: Geo.destination(from: c, bearing: b, distance: 2500)); if !out.contains(n) { out.append(n) } }
        guard let course else { return out }
        // Straight in front first, then to both sides: roads bend, and signal may be gone by then.
        for side in [0.0, -30, 30] {
            var d = 4000.0
            while d <= (side == 0 ? reach : reach / 2) { let n = WikiCell(containing: Geo.destination(from: c, bearing: course + side, distance: d)); if !out.contains(n) { out.append(n) }; d += 4000 }
        }
        return out
    }
}

/// One article as the API returns it.
public struct WikiPage: Decodable, Sendable {
    public struct Point: Decodable, Sendable { public var lat: Double; public var lon: Double }
    public struct Category: Decodable, Sendable { public var title: String }
    public var pageid: Int
    public var title: String
    public var length: Int?
    public var extract: String?
    public var description: String?
    public var coordinates: [Point]?
    public var categories: [Category]?
}

/// Requests to Wikipedia's free API (https://www.mediawiki.org/wiki/API:Etiquette: a User-Agent that names the app,
/// one request at a time, results cached).
public enum WikiAPI {
    public static let endpoint = "https://en.wikipedia.org/w/api.php"
    public static let crowded = 500

    private static func url(_ q: [(String, String)]) -> URL {
        var c = URLComponents(string: endpoint)!
        c.queryItems = ([("action", "query"), ("format", "json"), ("formatversion", "2"), ("maxlag", "5")] + q).map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.url!
    }
    /// Which articles are in a square (titles, places, lengths).
    public static func places(_ cell: WikiCell) -> URL {
        url([("generator", "geosearch"), ("ggscoord", String(format: "%.3f|%.3f", cell.center.lat, cell.center.lon)), ("ggsradius", "\(cell.radius)"),
             ("ggslimit", "\(crowded)"), ("prop", "info|coordinates"), ("colimit", "500")])
    }
    /// Opening paragraphs, short descriptions and categories of up to 20 articles.
    public static func openings(_ ids: [Int]) -> URL {
        url([("pageids", ids.prefix(20).map(String.init).joined(separator: "|")), ("prop", "extracts|categories|description"), ("exintro", "1"), ("explaintext", "1"),
             ("exlimit", "20"), ("clshow", "!hidden"), ("cllimit", "500")])
    }
    /// A whole article, for towns whose opening is only statistics: the History section is what's worth telling.
    public static func article(_ id: Int) -> URL {
        url([("pageids", "\(id)"), ("prop", "extracts"), ("explaintext", "1"), ("exsectionformat", "wiki")])
    }
    private struct Reply: Decodable { struct Q: Decodable { var pages: [WikiPage]? }; struct Err: Decodable { var code: String }; var query: Q?; var error: Err? }
    public enum Failure: Error { case api(String) }
    public static func pages(_ data: Data) throws -> [WikiPage] {
        let r = try JSONDecoder().decode(Reply.self, from: data)
        if let e = r.error { throw Failure.api(e.code) }
        return r.query?.pages ?? []
    }
}

/// Builds short stories from Wikipedia articles: the article's own sentences, trimmed and cleaned for the ear.
/// A sentence is used whole or not at all; nothing is reworded.
public enum WikiStories {
    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    // MARK: Which articles

    static let dullTitle = rx(#"^(list of|lists of|timeline of|index of|\d{4}\b)|\b(township|school district|high school|middle school|elementary school|shopping|mall|plaza|season|election|v\.|conference|championships?|marathon|route \d+|highway \d+|interstate \d+)\b|^[WK][A-Z]{2,3}(-|\b)(?![a-z])"#)
    static let dullKind = rx(#"\b(radio|television|tv) station|broadcast|township|school district|shopping (mall|center|centre)|(public|private|charter|secondary|high|middle|elementary) school|census-designated|electoral|zip code|disambiguation|hotel chain|restaurant|night ?club|consulate|embassy|law firm|record label|bus (route|station|line)|parking|apartment|condominium|office building|business|company|corporation|nonprofit|non-profit|organi[sz]ation|association|magazine|newspaper|journal|website|sports team|soccer|football team|basketball team|fraternity|sorority|band\b|politician|businessman|businesswoman|academic department|research (center|institute|group)|hospital|medical (center|school)|law school|day school|preschool|diocese|clinic|bank"#)
    static let dullOpening = rx(#"^.{0,90}\b(is|are) (a|an|the) ([\w-]+ ){0,4}(hospital|medical center|(montessori|elementary|middle|high|law|day|preparatory|charter|business) school|school of|radio station|television station|diocese|law firm|company)\b"#)
    static let dullCategory = rx(#"\b(living people|companies based|companies established|radio stations|television stations|shopping malls|school districts|public high schools|townships in|lists of|disambiguation|organizations based|non-profit|restaurants in|hotels in|law firms|electoral|sports teams|nightclubs|gay |lgbtq?|think tanks)"#)
    /// Told badly, or not something to spring on a passenger: articles that are mostly a crime, a death or a disaster.
    static let grim = rx(#"\b(murder\w*|killings?|killed|killer|massacres?|shootings?|shot (and|dead|to)|lynch\w*|homicides?|suicides?|rap(e|ed|ist)|sexual\w*|molest\w*|abus(e|ed|ive)|kidnap\w*|abduct\w*|bombings?|terroris\w*|execut(ed|ion|ions)|genocide|assassinat\w*|stabb\w*|strangl\w*|manslaughter|corpses?|died|deaths?|dead|deadly|fatal\w*|drown\w*|disasters?|air crash|plane crash|crash(es|ed)?|victims?|slave(s|ry)?|enslaved|slaveholder|internment|asylum|prisons?|prisoners?|arson|riots?|epidemic|abortion|nazi|ku klux)\b"#)
    static let grimCategory = rx(#"\b(murders?|crimes?|massacres|mass shootings|lynching\w*|disasters|accidents|incidents|deaths|suicides|terroris\w*|riots|attacks|kidnapping\w*|prisons|cemeteries of|controversies|scandals|racially)\b"#)

    // MARK: Which sentences

    static let dullSentence = rx(#"\b(census|population|inhabitants|zip code|area code|time zone|elevation|above sea level|square (miles|kilomet|feet|met)|sq (mi|ft|km)|acres|hectares|km2?|metropolitan (statistical )?area|micropolitan|statistical area|median|per capita|households|enrol\w+|students|website|licensed|unincorporated area|gnis|fips|post office box|traffic|average daily|contributing (buildings?|structures?|propert(y|ies)|sites?|resources?)|listed on the national register|added to the national register|boundary increase|coordinates|hosts? (the )?annual|as of (19|20)\d\d|currently|(is|are) (served|operated|owned|administered|sponsored) by|owned and operated|is (the|its) (current )?minister|current (rector|pastor|president|principal|mayor|owner|director|chair\w*)|(rector|pastor|bishop|principal|superintendent|headmaster|ceo) (is|was)|revenues?|profit|budget|donors?|accredit\w+|tuition|admission|free of charge|open to the public daily|(members|membership|attendance|circulation) (in|of|was|were)|reported|wi-fi|bookmobile|computers|(island|side|high-level|low-level) platforms?|accessible|headhouses?|handicapped|single track|parish of|diocese of|\d[\d,]*-seat|multi-purpose|parking spaces|bus routes?|stops? (at|on)|property includes|outbuildings|grades? \d|headquarter\w*|see also|not to be confused|may refer to|refers to)\b|⁄|\+\d|[=\[\]{}|<>]|:$|https?:"#)
    static let spark = rx(#"\b(1[5-9]\d\d|named (for|after|by|in honor)|known (for|as)|nicknam\w+|oldest|largest|longest|tallest|first|last|only|earliest|original\w*|built|founded|settle[dr]s?|opened|railroad|railway|steamboat|ferry|mill|coal|oil|canal|fort|battle|war|treaty|tribe|native|indian|president|invent\w+|discover\w+|famous|legend|ghost|flood|glacier|architect|designed|burned|abandoned|moved|restored|museum|visited|slept|underground railroad)\b"#)
    /// What makes someone say "huh": a name's origin, a first, a last, a legend, a turn of events.
    static let telling = rx(#"\b(named (for|after|by|in honor)|name (comes|came|derives|is derived|means|refers)|nicknam\w+|known (locally )?as the|oldest|largest|longest|tallest|smallest|the (first|last|only)|only (surviving|remaining|known)|earliest|steamboat|ferry|battle|treaty|tribe|native american|president|lincoln|invent\w+|discover\w+|famous\w*|legend\w*|ghosts?|haunted|flood\w*|glacier\w*|burned|fire|abandoned|moved|relocated|underground railroad|utopian|vanished|destroyed|rebuilt|unusual|unique|secret|hidden|mystery|unknown|never|once|gold|treasure|circus|baseball|rebellion|revolutionary|civil war|world war|pioneer\w*|immigrants?|feud|dispute\w*|controvers\w*|despite|instead)\b"#)
    /// A sentence that leans on the one before it: unusable if that one was dropped.
    static let leans = rx(#"^(the other|it|its|this|that|these|those|they|their|he|his|she|her|there|then|however|also|but|and|both|another|other|such|the (former|latter|same|two|three|others?)|in addition|additionally|furthermore|as a result|by then|at that time|after that|during this|instead|later|afterwards?|subsequently|today|meanwhile|thus|therefore|nevertheless|since then|for this reason)\b"#)

    static let shorts: Set<String> = ["mr", "mrs", "ms", "dr", "st", "sts", "jr", "sr", "no", "gen", "col", "capt", "lt", "maj", "sgt", "gov", "sen", "rep", "rev", "prof", "mt", "ft",
        "vs", "inc", "co", "corp", "ltd", "bros", "ave", "blvd", "rd", "dept", "univ", "est", "approx", "ca", "c", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sept", "sep", "oct", "nov", "dec", "ph.d"]

    static let openers: Set<String> = ["the", "it", "in", "its", "he", "she", "they", "this", "these", "a", "an", "at", "on", "by", "as", "after", "before", "during", "when", "there", "from", "since", "today", "one", "some", "many", "most", "although", "while", "for", "with"]

    /// Splits on sentence ends, knowing initials and abbreviations ("St. Louis", "J. P. Morgan", "U.S. Army").
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = [], cur: [Substring] = []
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\u{a0}" || $0 == "\n" })
        for (i, w) in words.enumerated() {
            cur.append(w)
            let bare = w.trimmingCharacters(in: CharacterSet(charactersIn: "\"”’')"))
            guard let end = bare.last, end == "." || end == "!" || end == "?" else { continue }
            if i + 1 < words.count {
                let next = words[i + 1].drop { "\"“‘'(".contains($0) }
                guard let f = next.first, f.isUppercase || f.isNumber else { continue }
                if end == "." {
                    let stem = bare.dropLast().lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "(\"“'"))
                    // "T.H. Chan", "U.S. Army": initials end a sentence only when an ordinary opening word follows.
                    if stem.range(of: #"^([a-z]\.)+[a-z]$"#, options: .regularExpression) != nil, !openers.contains(next.lowercased()) { continue }
                    if shorts.contains(stem) || (stem.count == 1 && stem.first!.isLetter) { continue }
                }
            }
            out.append(cur.joined(separator: " ")); cur = []
        }
        if !cur.isEmpty { out.append(cur.joined(separator: " ")) }
        return out
    }

    /// Removes what can't be heard: parentheses, footnote marks, pronunciations. Words that stay are the article's.
    public static func clean(_ text: String) -> String {
        var out = "", depth = 0
        for ch in text {
            if ch == "(" || ch == "[" { depth += 1; continue }
            if ch == ")" || ch == "]" { if depth > 0 { depth -= 1; continue } }
            if depth == 0 { out.append(ch) }
        }
        for (a, b) in [("\u{a0}", " "), ("\u{200b}", ""), ("\u{202f}", " "), ("\u{2009}", " "), (" & ", " and "), ("&", " and "), ("\n", " ")] { out = out.replacingOccurrences(of: a, with: b) }
        out = out.replacingOccurrences(of: #"/[^/ ]*[ˈˌəɪʊɔæɑɛʌθðŋʃʒː][^/]*/"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\b(in |around )?(c\.|ca\.|circa) ?(?=\d)"#, with: "around ", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+([,.;:])"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #",(\s*,)+"#, with: ",", options: .regularExpression)
        out = out.replacingOccurrences(of: #",\."#, with: ".", options: .regularExpression)
        // "…, Illinois, United States." The country is no news to anyone in the car.
        out = out.replacingOccurrences(of: #", (in the )?(United States|USA|US|U\.S\.)( of America)?(?=[.,;]|$)"#, with: "", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func words(_ s: String) -> Int { s.split(separator: " ").count }

    /// Picks whole sentences, in order. Stops at anything grim, or a word that sounds like a direction;
    /// skips dull ones together with the sentences that lean on them.
    static func choose(_ all: [String], maxWords: Int, needsDefinition: Bool) -> [String] {
        var out: [String] = [], n = 0, dropped = false
        for (i, s) in all.enumerated() {
            let w = words(s)
            if has(grim, s) || !StoryText.directionWords(in: s).isEmpty || s.contains("|") || !".!?\"”".contains(s.last ?? " ") {
                if i == 0 && needsDefinition { return [] }
                break
            }
            let quotes = s.filter { $0 == "\"" }.count
            // Half a quotation makes no sense out loud.
            if quotes % 2 == 1 || s.contains(":\"") { if i == 0 && needsDefinition { return [] }; break }
            let dull = (i == 0 && needsDefinition) ? w > 45 : (has(dullSentence, s) || w > 36 || w < 4)
            if dull || (dropped && has(leans, s)) {
                if i == 0 && needsDefinition { return [] }
                dropped = true; continue
            }
            if n + w > maxWords { break }
            dropped = false
            out.append(s); n += w
        }
        return out
    }

    // MARK: Building

    static let kinds: [(NSRegularExpression, StoryCategory, Double, Double)] = [   // what it is, topic, quality, radius (m)
        (rx(#"\b(covered bridge|bridge|viaduct|aqueduct)\b"#), .transport, 0.55, 2500),
        (rx(#"\b(railroad|railway|train station|depot|roundhouse|canal|tunnel|ferry|trail|stagecoach|turnpike|lighthouse|airport|airfield)\b"#), .transport, 0.5, 2500),
        (rx(#"\b(fort|battle|battlefield|arsenal|monument|memorial|archaeological|mound|earthworks|treaty|mission|settlement|ghost town|former (town|village|community|settlement))\b"#), .history, 0.55, 3500),
        (rx(#"\b(river|creek|lake|pond|bayou|swamp|waterfall|spring|dam|reservoir|harbor|island|wetland)\b"#), .water, 0.5, 4000),
        (rx(#"\b(mill|factory|mine|brewery|distillery|quarry|power (plant|station)|refinery|furnace|foundry|works|store)\b"#), .industry, 0.5, 2000),
        (rx(#"\b(hill|mountain|forest|nature|preserve|prairie|cave|geolog\w+|crater|state park|park|garden|arboretum|farm|barn)\b"#), .land, 0.45, 2500),
        (rx(#"\b(stadium|ballpark|arena|racetrack|speedway|velodrome)\b"#), .sports, 0.45, 2500),
        (rx(#"\b(theat(er|re)|opera house|museum|library|courthouse|city hall|jail|tavern|inn|observatory|college|university|church|cathedral|synagogue|temple|meeting house|historic (house|place|home|building|district)|mansion|house|building|skyscraper|tower|statue|sculpture|cemetery|school|district|square|street)\b"#), .places, 0.4, 1800),
        (rx(#"\b(city|town|village|hamlet|community|county|neighborhood|neighbourhood|settlement)\b"#), .places, 0.45, 5000),
    ]
    static let town = rx(#"\b(city|town|village|hamlet|community|borough|human settlement)\b"#)

    /// Titles worth asking about, best first. Length is a fair sign that there's something to tell.
    public static func shortlist(_ pages: [WikiPage], skipping titles: Set<String> = [], limit: Int = 60) -> [WikiPage] {
        Array(pages.filter { !has(dullTitle, $0.title) && !has(grim, $0.title) && !titles.contains($0.title) && ($0.length ?? 0) > 1200 && $0.coordinates?.first != nil }
            .sorted { ($0.length ?? 0, $1.pageid) > ($1.length ?? 0, $0.pageid) }.prefix(limit))
    }

    public static func isTown(_ p: WikiPage) -> Bool { has(town, p.description ?? "") }

    /// The History (or Etymology) section of a whole article.
    static func history(_ article: String) -> String? {
        let parts = article.components(separatedBy: "\n== ")
        for p in parts.dropFirst() {
            let head = p.prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces).lowercased()
            guard head.hasPrefix("history") || head.hasPrefix("etymology") || head.hasPrefix("name") || head.hasPrefix("early history") || head.hasPrefix("origin") else { continue }
            guard let r = p.range(of: "==") else { continue }
            let lines = p[r.upperBound...].split(separator: "\n").map(String.init).filter { !$0.hasPrefix("=") && words($0) > 5 }
            if !lines.isEmpty { return lines.joined(separator: " ") }
        }
        return nil
    }

    /// `article`: the full text, only used for towns. nil when there's nothing worth telling.
    public static func story(_ p: WikiPage, at point: WikiPage.Point, article: String? = nil) -> Story? {
        let about = p.description ?? "", cats = (p.categories ?? []).map(\.title).joined(separator: "\n")
        guard !has(dullTitle, p.title), !has(dullKind, about), !has(dullCategory, cats), !has(grim, p.title + " " + about), !has(grimCategory, cats) else { return nil }
        let intro = sentences(clean(p.extract ?? ""))
        guard let first = intro.first, !has(dullOpening, first) else { return nil }
        // Not about a person or a one-off event.
        if cats.range(of: #"\b\d{4} births\b"#, options: .regularExpression) != nil { return nil }
        var picked = choose(intro, maxWords: 95, needsDefinition: true)
        guard !picked.isEmpty else { return nil }
        if let article, let h = history(article) {
            let more = choose(sentences(clean(h)), maxWords: 80, needsDefinition: false).filter { !picked.contains($0) }
            if more.contains(where: { has(spark, $0) }) { picked = [picked[0]] + more }
        }
        let sparks = picked.filter { has(spark, $0) }.count
        let total = picked.reduce(0) { $0 + words($1) }
        guard sparks >= 1, total >= 20, picked.count >= 2 || (total >= 24 && sparks == 1) else { return nil }
        let text = about + " " + p.title + " " + first
        guard let k = kinds.first(where: { has($0.0, about + " " + p.title) }) ?? kinds.first(where: { has($0.0, text) }) else { return nil }
        var short: [String] = [], n = 0
        for s in picked { if !short.isEmpty && n + words(s) > 42 { break }; short.append(s); n += words(s) }
        // The short version must say something too; otherwise the town's name plus its first real fact.
        if !short.contains(where: { has(spark, $0) }), let i = picked.firstIndex(where: { has(spark, $0) }), !has(leans, picked[i]) { short = [picked[0], picked[i]] }
        let quality = storyQuality(base: k.2, picked, words: total)
        var url = URLComponents(string: "https://en.wikipedia.org")!
        url.path = "/wiki/" + p.title.replacingOccurrences(of: " ", with: "_")
        let s = Story(id: "wiki-\(p.pageid)", title: p.title, area: about, lat: point.lat, lon: point.lon, radius: k.3, category: k.1, long: picked, short: short,
                      sources: [StorySource(title: p.title, url: url.url?.absoluteString ?? "", license: "Wikipedia, CC BY-SA 4.0, shortened")],
                      check: "wikipedia", review: "automatic", quality: quality, mode: "any")
        return StoryText.problems(s).isEmpty ? s : nil
    }

    /// 0.2 for a bare description of a building, up to 0.75 for one with something to tell in most sentences.
    static func storyQuality(base: Double, _ picked: [String], words n: Int) -> Double {
        let told = picked.filter { has(telling, $0) }.count
        guard told > 0 else { return 0.2 }
        return ((min(0.75, base - 0.05 + Double(min(told, 4)) * 0.08 + (n > 45 ? 0.04 : 0))) * 100).rounded() / 100
    }

    /// The Wikipedia titles our own stories already cover.
    public static func covered(by own: [Story]) -> Set<String> {
        Set(own.flatMap(\.sources).compactMap { s in
            guard s.url.contains("wikipedia.org/wiki/"), let t = s.url.components(separatedBy: "/wiki/").last?.components(separatedBy: "#").first else { return nil }
            return (t.removingPercentEncoding ?? t).replacingOccurrences(of: "_", with: " ")
        })
    }
}

/// Collects one square's stories. The caller supplies the network, so the app, the tests and the library builder
/// run exactly the same steps. Requests go one at a time.
public enum WikiCollector {
    public static func stories(in cell: WikiCell, skipping titles: Set<String> = [], towns: Int = 8, limit: Int = 60,
                               fetch: @Sendable (URL) async throws -> Data) async throws -> [Story] {
        let found = try WikiAPI.pages(try await fetch(WikiAPI.places(cell)))
        if found.count >= WikiAPI.crowded, !cell.quarters.isEmpty {
            var out: [Story] = [], seen = Set<String>()
            for q in cell.quarters { out += try await stories(in: q, skipping: titles, towns: towns, limit: limit, fetch: fetch).filter { seen.insert($0.id).inserted } }
            return out
        }
        let list = WikiStories.shortlist(found, skipping: titles, limit: limit)
        let points = Dictionary(list.map { ($0.pageid, $0.coordinates![0]) }, uniquingKeysWith: { a, _ in a })
        var out: [Story] = [], townsLeft = towns
        for i in stride(from: 0, to: list.count, by: 20) {
            for p in try WikiAPI.pages(try await fetch(WikiAPI.openings(list[i..<min(i + 20, list.count)].map(\.pageid)))) {
                guard let at = points[p.pageid] else { continue }
                var article: String?
                if townsLeft > 0, WikiStories.isTown(p) {
                    townsLeft -= 1
                    article = try? WikiAPI.pages(try await fetch(WikiAPI.article(p.pageid))).first?.extract
                }
                if let s = WikiStories.story(p, at: at, article: article) { out.append(s) }
            }
        }
        return out
    }
}
