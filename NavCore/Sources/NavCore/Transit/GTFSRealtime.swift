import Foundation

/// The parts of a GTFS-realtime feed Freeman Nav uses: trip updates only.
/// Hand-written protobuf reader, so NavCore needs no dependencies.
/// Field numbers follow https://gtfs.org/documentation/realtime/proto/
public struct RealtimeFeed: Sendable, Equatable {
    public var timestamp: Date?
    public var trips: [RealtimeTrip]

    public init(timestamp: Date?, trips: [RealtimeTrip]) {
        self.timestamp = timestamp
        self.trips = trips
    }
}

public struct RealtimeTrip: Sendable, Equatable {
    public var tripID: String
    public var routeID: String?
    /// YYYYMMDD
    public var startDate: String?
    public var cancelled: Bool
    public var added: Bool
    public var stops: [RealtimeStopTime]
}

public struct RealtimeStopTime: Sendable, Equatable {
    public var stopID: String
    public var sequence: Int?
    public var arrival: Date?
    public var departure: Date?
    public var arrivalDelay: Int?
    public var departureDelay: Int?
    public var skipped: Bool
}

public enum RealtimeFeedError: Error, Equatable {
    case truncated
    case badWireType(Int)
    case notAFeed
}

public enum RealtimeFeedDecoder {
    /// Decodes trip updates. With `onlyTrips`, other trips are skimmed past without being parsed,
    /// which keeps a 500 KB feed cheap on the phone.
    public static func decode(_ data: Data, onlyTrips: Set<String>? = nil) throws -> RealtimeFeed {
        let bytes = [UInt8](data)
        guard let first = bytes.first, first == 0x0a else { throw RealtimeFeedError.notAFeed }
        return try bytes.withUnsafeBufferPointer { buf in
            var r = Reader(buf: buf, pos: 0, end: buf.count)
            var feed = RealtimeFeed(timestamp: nil, trips: [])
            while r.more {
                let (f, w) = try r.tag()
                if f == 1, w == 2 {
                    var h = try r.sub()
                    while h.more {
                        let (hf, hw) = try h.tag()
                        if hf == 3, hw == 0 { feed.timestamp = Date(timeIntervalSince1970: Double(try h.varint())) } else { try h.skip(hw) }
                    }
                } else if f == 2, w == 2 {
                    var e = try r.sub()
                    if let t = try entity(&e, only: onlyTrips) { feed.trips.append(t) }
                } else {
                    try r.skip(w)
                }
            }
            return feed
        }
    }

    private static func entity(_ e: inout Reader, only: Set<String>?) throws -> RealtimeTrip? {
        var deleted = false
        var update: Reader?
        while e.more {
            let (f, w) = try e.tag()
            if f == 2, w == 0 { deleted = try e.varint() != 0 }
            else if f == 3, w == 2 { update = try e.sub() }
            else { try e.skip(w) }
        }
        guard !deleted, var u = update else { return nil }
        if let only {
            var peek = u
            guard let id = try tripID(&peek), only.contains(id) else { return nil }
        }
        return try tripUpdate(&u)
    }

    /// The trip id inside a TripUpdate, without decoding the rest.
    private static func tripID(_ u: inout Reader) throws -> String? {
        while u.more {
            let (f, w) = try u.tag()
            if f == 1, w == 2 {
                var d = try u.sub()
                while d.more {
                    let (df, dw) = try d.tag()
                    if df == 1, dw == 2 { return try d.string() }
                    try d.skip(dw)
                }
                return nil
            }
            try u.skip(w)
        }
        return nil
    }

    private static func tripUpdate(_ u: inout Reader) throws -> RealtimeTrip? {
        var t = RealtimeTrip(tripID: "", routeID: nil, startDate: nil, cancelled: false, added: false, stops: [])
        while u.more {
            let (f, w) = try u.tag()
            if f == 1, w == 2 {
                var d = try u.sub()
                while d.more {
                    let (df, dw) = try d.tag()
                    switch (df, dw) {
                    case (1, 2): t.tripID = try d.string()
                    case (3, 2): t.startDate = try d.string()
                    case (5, 2): t.routeID = try d.string()
                    case (4, 0):
                        let rel = try d.varint()
                        t.added = rel == 1            // ADDED
                        t.cancelled = rel == 3 || rel == 7 // CANCELED, DELETED
                    default: try d.skip(dw)
                    }
                }
            } else if f == 2, w == 2 {
                var s = try u.sub()
                t.stops.append(try stopTime(&s))
            } else {
                try u.skip(w)
            }
        }
        return t.tripID.isEmpty ? nil : t
    }

    private static func stopTime(_ s: inout Reader) throws -> RealtimeStopTime {
        var st = RealtimeStopTime(stopID: "", sequence: nil, arrival: nil, departure: nil, arrivalDelay: nil, departureDelay: nil, skipped: false)
        while s.more {
            let (f, w) = try s.tag()
            switch (f, w) {
            case (1, 0): st.sequence = Int(truncatingIfNeeded: try s.varint())
            case (4, 2): st.stopID = try s.string()
            case (2, 2):
                var e = try s.sub()
                let ev = try event(&e)
                st.arrival = ev.time; st.arrivalDelay = ev.delay
            case (3, 2):
                var e = try s.sub()
                let ev = try event(&e)
                st.departure = ev.time; st.departureDelay = ev.delay
            case (5, 0): st.skipped = try s.varint() == 1 // SKIPPED (2 = NO_DATA is not a skip)
            default: try s.skip(w)
            }
        }
        return st
    }

    private static func event(_ e: inout Reader) throws -> (time: Date?, delay: Int?) {
        var time: Date?
        var delay: Int?
        while e.more {
            let (f, w) = try e.tag()
            if f == 1, w == 0 { delay = Int(Int32(truncatingIfNeeded: try e.varint())) }
            else if f == 2, w == 0 {
                let v = Int64(bitPattern: try e.varint())
                // 0 means "no time" (Pace sends arrival events with only a delay).
                time = v > 0 ? Date(timeIntervalSince1970: Double(v)) : nil
            } else { try e.skip(w) }
        }
        return (time, delay)
    }

    struct Reader {
        let buf: UnsafeBufferPointer<UInt8>
        var pos: Int
        let end: Int

        var more: Bool { pos < end }

        mutating func varint() throws -> UInt64 {
            var x: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard pos < end, shift < 64 else { throw RealtimeFeedError.truncated }
                let b = buf[pos]; pos += 1
                x |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return x }
                shift += 7
            }
        }

        mutating func tag() throws -> (Int, Int) {
            let t = try varint()
            return (Int(t >> 3), Int(t & 7))
        }

        mutating func sub() throws -> Reader {
            guard let len = Int(exactly: try varint()), len <= end - pos else { throw RealtimeFeedError.truncated }
            let r = Reader(buf: buf, pos: pos, end: pos + len)
            pos += len
            return r
        }

        mutating func string() throws -> String {
            let r = try sub()
            return String(decoding: UnsafeBufferPointer(rebasing: buf[r.pos..<r.end]), as: UTF8.self)
        }

        mutating func skip(_ wire: Int) throws {
            switch wire {
            case 0: _ = try varint()
            case 1: guard end - pos >= 8 else { throw RealtimeFeedError.truncated }; pos += 8
            case 2:
                guard let len = Int(exactly: try varint()), len <= end - pos else { throw RealtimeFeedError.truncated }
                pos += len
            case 5: guard end - pos >= 4 else { throw RealtimeFeedError.truncated }; pos += 4
            default: throw RealtimeFeedError.badWireType(wire)
            }
            if pos > end { throw RealtimeFeedError.truncated }
        }
    }
}
