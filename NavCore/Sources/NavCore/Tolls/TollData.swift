import Foundation

/// How the driver pays tolls. Prices differ by payment and, at some agencies, by the state that issued the tag.
public enum TollPayment: String, CaseIterable, Codable, Sendable {
    case ezpassMA = "ezpass_ma"
    case ipass = "ipass"
    case ezpassOther = "ezpass_other"
    case none = "none"

    public var label: String {
        switch self {
        case .ezpassMA: return "E-ZPass MA"
        case .ipass: return "I-PASS"
        case .ezpassOther: return "Other E-ZPass"
        case .none: return "No transponder"
        }
    }
}

/// A 2-axle car's price at one toll for each payment. nil = the official price isn't known.
public struct TollRates: Codable, Sendable, Equatable {
    public var ezpassMA: Double?
    public var ipass: Double?
    public var ezpassOther: Double?
    public var none: Double?

    enum CodingKeys: String, CodingKey {
        case ezpassMA = "ezpass_ma", ipass, ezpassOther = "ezpass_other", none
    }

    public init(ezpassMA: Double?, ipass: Double?, ezpassOther: Double?, none: Double?) {
        self.ezpassMA = ezpassMA; self.ipass = ipass; self.ezpassOther = ezpassOther; self.none = none
    }

    public func price(_ payment: TollPayment) -> Double? {
        switch payment {
        case .ezpassMA: return ezpassMA
        case .ipass: return ipass
        case .ezpassOther: return ezpassOther
        case .none: return none
        }
    }

    var all: [Double?] { [ezpassMA, ipass, ezpassOther, none] }
}

public struct TollAgency: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var timeZone: String
    /// Date the prices were last checked against the agency's own source (yyyy-MM-dd).
    public var checked: String
    /// verified, partial or unknown.
    public var status: String
    public var sources: [String]
    public var noTransponder: String?
    public var notes: [String]
}

/// Prices valid from one local date to another (inclusive; `to` nil = still in force).
public struct TollPricePeriod: Codable, Sendable, Equatable {
    public var from: String
    public var to: String?
    public var rates: TollRates?
    /// Entry code → exit code → price, for roads that charge by where you get on and off.
    public var matrix: [String: [String: MatrixCell]]?

    public struct MatrixCell: Codable, Sendable, Equatable {
        public var rates: TollRates
    }

    func covers(_ day: String) -> Bool { from <= day && (to.map { day <= $0 } ?? true) }
}

public struct TollPoint: Codable, Sendable, Equatable {
    public var id: String
    public var agency: String
    /// Points in one group are one toll: passing several of them in a row counts once.
    public var group: String
    public var name: String
    public var road: String
    public var lat: Double
    public var lon: Double
    /// Direction of travel that is charged, degrees from north, ± tolerance.
    public var bearing: Double
    public var tolerance: Double
    /// gantry, ticket (entry/exit system), or zone (a charge that isn't included).
    public var kind: String
    /// Key into `TollData.prices`; nil = price unknown.
    public var price: String?
    public var system: String?
    public var code: String?
    /// How close the route must pass, meters (nil = the matcher's default, 25 m). Ramp booths use less, because
    /// mainline traffic often passes them 15-25 m away.
    public var radius: Double?
    /// Counted in either direction. Set for tolls with no official price, where the charged direction isn't
    /// confirmed either: better "At least $X" than a total that may be missing a toll.
    public var bothWays: Bool?

    public var coordinate: Coordinate { Coordinate(lat: lat, lon: lon) }
}

public struct TollData: Codable, Sendable, Equatable {
    public var schema: Int
    public var version: String
    public var agencies: [TollAgency]
    public var prices: [String: [TollPricePeriod]]
    public var systems: [String: [TollPricePeriod]]
    public var points: [TollPoint]

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case damaged(String)
        case impossiblePrice(String)
        case missingAgency(String)
        case brokenReference(String)

        public var description: String {
            switch self {
            case .damaged(let s): return "damaged file: \(s)"
            case .impossiblePrice(let s): return "impossible price: \(s)"
            case .missingAgency(let s): return "agency missing: \(s)"
            case .brokenReference(let s): return "broken reference: \(s)"
            }
        }
    }

    /// Decodes and checks a toll file. A file that fails is never used; the app keeps its last good one.
    public static func load(_ data: Data, replacing previous: TollData? = nil) throws -> TollData {
        let d: TollData
        do { d = try JSONDecoder().decode(TollData.self, from: data) } catch { throw Problem.damaged("\(error)") }
        try d.validate(replacing: previous)
        return d
    }

    public func validate(replacing previous: TollData? = nil) throws {
        guard schema == 1, !agencies.isEmpty, !points.isEmpty else { throw Problem.damaged("schema \(schema)") }
        func check(_ r: TollRates, _ where_: String) throws {
            for v in r.all.compactMap({ $0 }) where !(0...100).contains(v) || !v.isFinite {
                throw Problem.impossiblePrice("\(where_): \(v)")
            }
        }
        for (key, periods) in prices.merging(systems, uniquingKeysWith: { a, _ in a }) {
            for p in periods {
                if let r = p.rates { try check(r, key) }
                for (from, row) in p.matrix ?? [:] { for (to, cell) in row { try check(cell.rates, "\(key) \(from)-\(to)") } }
                if let to = p.to, to < p.from { throw Problem.damaged("\(key) ends before it starts") }
            }
        }
        let ids = Set(agencies.map(\.id))
        for p in points {
            guard ids.contains(p.agency) else { throw Problem.brokenReference(p.id) }
            if let k = p.price, prices[k] == nil { throw Problem.brokenReference(p.id) }
            if let s = p.system, systems[s] == nil { throw Problem.brokenReference(p.id) }
        }
        if let previous {
            for a in previous.agencies where !ids.contains(a.id) { throw Problem.missingAgency(a.id) }
        }
    }

    public func agency(_ id: String) -> TollAgency? { agencies.first { $0.id == id } }

    /// Agencies whose prices were last checked more than `months` before `now`.
    public func stale(at now: Date, months: Int = 6) -> [TollAgency] {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        guard let limit = Calendar(identifier: .gregorian).date(byAdding: .month, value: -months, to: now) else { return [] }
        return agencies.filter { a in f.date(from: a.checked).map { $0 < limit } ?? true }
    }
}
