import Foundation

/// Just Ride: no destination and no directions. Tells stories about what's near and coming up.
public struct RideConfig: Sendable {
    public var level: StoryLevel = .more
    public var categories: Set<StoryCategory> = Set(StoryCategory.allCases)
    /// The first story waits only this long (for a fix with a heading and the first downloads).
    public var firstDelay = 8.0
    /// Quiet between stories.
    public var gap: Double { level == .some ? 210 : 120 }
    /// If nothing good is close after the gap, look farther (and behind) once this much more time has passed.
    public var widenAfter = 45.0
    /// Stops by itself after this long without moving.
    public var idleStop = 600.0
    /// With no fixes at all (a tunnel) "not moving" can't be known, so wait longer.
    public var blindStop = 1800.0
    public init() {}
}

public struct RideTick: Sendable {
    public var time: Double
    /// The last fix, and how old it is in seconds.
    public var coordinate: Coordinate
    public var fixAge: Double
    public var accuracy: Double
    public var speed: Double
    public var course: Double?
    public var daylight: Bool
    public var month: Int
    /// A rail line the fixes clearly follow, with the direction of travel.
    public var rail: RailMatch?
    public init(time: Double, coordinate: Coordinate, fixAge: Double = 0, accuracy: Double = 10, speed: Double, course: Double?,
                daylight: Bool = true, month: Int = 6, rail: RailMatch? = nil) {
        self.time = time; self.coordinate = coordinate; self.fixAge = fixAge; self.accuracy = accuracy; self.speed = speed
        self.course = course; self.daylight = daylight; self.month = month; self.rail = rail
    }
}

public struct RideDirector: Sendable {
    public var config: RideConfig
    public private(set) var memory: StoryMemory
    public var durations: any StoryDurations
    public private(set) var quiet: StoryQuiet = .nothingNearby
    public private(set) var shouldStop = false
    public private(set) var heardThisTrip: [String] = []

    private var stories: [String: Story] = [:]
    private var greetings: [Story] = []
    private var greeted = false
    private var start: Double?
    private var lastEnd: Double?
    private var lastID: String?
    private var lastCategory: StoryCategory?
    private var dropped: Set<String> = []
    private var playing: (playback: StoryPlayback, sentence: Int)?
    private var paused: (playback: StoryPlayback, at: Double)?
    private var anchor: Coordinate?
    private var lastMoved = 0.0

    public init(stories: [Story], memory: StoryMemory = StoryMemory(), config: RideConfig = RideConfig(),
                durations: any StoryDurations = EstimatedStoryDurations()) {
        self.config = config; self.memory = memory; self.durations = durations
        add(stories)
    }

    /// New downloads. A story already here is replaced.
    public mutating func add(_ list: [Story]) {
        for s in list where s.kind == .story || s.kind == .crossing { stories[s.id] = s }
        greetings += list.filter { $0.kind == .opening }
    }
    public var storyCount: Int { stories.count }
    public var isPlaying: Bool { playing != nil }
    public var carry: StoryCarry { StoryCarry(memory: memory, heard: heardThisTrip, lastEnd: lastEnd, lastID: lastID) }

    /// Continues from a route that just ended.
    public mutating func take(_ c: StoryCarry) {
        memory = c.memory; heardThisTrip = c.heard; lastEnd = c.lastEnd; lastID = c.lastID; greeted = true
    }

    public mutating func rate(_ id: String, _ r: StoryMemory.Rating?) { memory.ratings[id] = r }

    // MARK: Playback events

    public mutating func sentenceStarted(_ i: Int, at time: Double) { playing?.sentence = i }

    public mutating func playbackFinished(at time: Double) {
        guard let p = playing else { return }
        playing = nil
        // The hello doesn't count: the first story follows it.
        if p.playback.story.kind != .opening { lastEnd = time }
        markHeard(p.playback.story.id, at: time)
    }

    /// A call or Siri took the audio: pick up at the same sentence afterwards.
    public mutating func interrupted(at time: Double) {
        guard let p = playing else { return }
        playing = nil
        let link = p.playback.connector == nil ? 0 : 1
        let from = p.playback.fromSentence + max(0, p.sentence - link)
        if p.playback.story.sentences(p.playback.version).indices.contains(from) {
            paused = (StoryPlayback(story: p.playback.story, version: p.playback.version, fromSentence: from, connector: nil), time)
        }
    }

    public mutating func skip(at time: Double) -> [StoryCommand] {
        guard let p = playing else { return [] }
        playing = nil; lastEnd = time
        dropped.insert(p.playback.story.id)
        return [.stopNow]
    }

    // MARK: The tick

    public mutating func tick(_ t: RideTick) -> [StoryCommand] {
        if start == nil { start = t.time; lastMoved = t.time }
        let blind = t.fixAge > 20
        if anchor == nil { anchor = t.coordinate }
        if !blind, let a = anchor, t.accuracy <= 65, Geo.distance(a, t.coordinate) > 80 { anchor = t.coordinate; lastMoved = t.time }
        if t.time - lastMoved >= (blind ? config.blindStop : config.idleStop) {
            shouldStop = true; quiet = .parked
            guard playing != nil else { return [] }
            playing = nil
            return [.stopNow]
        }
        guard config.level != .off else {
            quiet = .off
            guard playing != nil else { return [] }
            playing = nil; lastEnd = t.time
            return [.fadeOut]
        }
        if playing != nil { quiet = .speaking; return [] }
        if let p = paused {
            paused = nil
            if t.time - p.at < 900 { return [.play(begin(p.playback))] }
        }
        if !greeted, t.time - start! >= 3 {
            greeted = true
            if t.speed > 1.5, let o = StoryRules.greeting(.opening, greetings, at: t.coordinate, memory: memory) {
                return [.play(begin(StoryPlayback(story: o, version: .short, fromSentence: 0, connector: nil)))]
            }
        }
        let since: Double
        if let e = lastEnd {
            since = t.time - e - config.gap
        } else {
            since = t.time - start! - config.firstDelay
        }
        guard since >= 0 else { quiet = .gap; return [] }
        guard let best = pick(t, widen: since < config.widenAfter ? 1 : since < 180 ? 2 : 3, now: t.time) else { quiet = .nothingNearby; return [] }
        let link = connector(for: best, at: t.time)
        return [.play(begin(StoryPlayback(story: best, version: .long, fromSentence: 0, connector: link, linkedFrom: link == nil ? nil : lastID)))]
    }

    /// The closest good story, whatever was heard before: "Tell me one now".
    public static func nearest(_ stories: [Story], to c: Coordinate, memory: StoryMemory, avoiding last: String? = nil, within: Double = 40_000) -> Story? {
        stories.filter { $0.kind == .story && memory.ratings[$0.id] != .never && $0.id != last }
            .map { ($0, Geo.distance($0.coordinate, c)) }.filter { $0.1 <= within }
            .min { score($0, memory) < score($1, memory) }?.0
    }
    private static func score(_ x: (Story, Double), _ m: StoryMemory) -> Double {
        x.1 - x.0.quality * 2000 + (m.lastHeard(x.0.id) == nil ? 0 : 15_000)
    }

    // MARK: Choosing

    private func pick(_ t: RideTick, widen: Double, now: Double) -> Story? {
        let wide = widen > 1
        // With no fix the train or car has moved on by an unknown amount: look around a growing circle.
        let coasted = t.fixAge > 20 ? min(6000, t.fixAge * max(8, t.speed)) : 0
        let base = (t.speed < 3 ? 900.0 : t.speed < 14 ? 2500 : 6000) * widen + coasted
        let moving = t.speed > 1.5 && t.fixAge <= 20
        var out: [(story: Story, score: Double)] = []
        let latPad = max(base, 12_000) / 111_000   // cheap test before the real distance
        for s in stories.values {
            guard abs(s.lat - t.coordinate.lat) < latPad * 1.2 else { continue }
            guard s.mode != "rail" || t.rail != nil, s.mode != "road" || t.rail == nil else { continue }
            guard StoryRules.canTell(s, categories: config.categories, memory: memory, daylight: t.daylight, month: t.month, course: t.course),
                  !dropped.contains(s.id), !heardThisTrip.contains(s.id) else { continue }
            let reach = max(base, min(s.radius, 10_000))
            let d = Geo.distance(t.coordinate, s.coordinate)
            guard d <= reach else { continue }
            var x = StoryRules.appeal(s, last: lastCategory, memory: memory) + (1 - d / reach) * 1.2
            if connector(for: s, at: now) != nil { x += 1 }
            var ahead: Double?          // 1 straight ahead ... -1 behind
            if let r = t.rail { ahead = r.isAhead(s.coordinate) ? 1 : -1 }
            else if moving, let c = t.course { ahead = cos(Geo.rad(Geo.angleDiff(from: c, to: Geo.bearing(t.coordinate, s.coordinate)))) }
            if let a = ahead {
                // Already passed: only when nothing is coming up, unless it's right here.
                if a < -0.2 && d > 400 && !wide { continue }
                x += a * (d > 400 ? 1.0 : 0.2)
            }
            out.append((s, x))
        }
        return StoryRepeat.allowed(out, id: { $0.story.id }, memory: memory, now: now)
            .max { ($0.score, $1.story.id) < ($1.score, $0.story.id) }?.story
    }

    private func connector(for s: Story, at now: Double) -> String? {
        guard let last = lastID, let e = lastEnd, now - e < 900 else { return nil }
        return s.links?[last]
    }

    private mutating func begin(_ p: StoryPlayback) -> StoryPlayback {
        playing = (p, 0); quiet = .speaking
        if p.story.kind != .opening { lastID = p.story.id; lastCategory = p.story.category }
        return p
    }

    private mutating func markHeard(_ id: String, at time: Double) {
        guard !heardThisTrip.contains(id) else { return }
        heardThisTrip.append(id); memory.markHeard(id, at: time)
    }
}

/// Rules shared by both directors.
enum StoryRules {
    /// An opening or arrival line: one not heard yet (the place's own first), then the one heard longest ago.
    static func greeting(_ kind: StoryKind, _ all: [Story], at c: Coordinate, memory: StoryMemory) -> Story? {
        all.filter { $0.kind == kind && memory.ratings[$0.id] != .never && ($0.isAnywhere || Geo.distance($0.coordinate, c) <= $0.radius) }
            .min { a, b in
                let x = memory.lastHeard(a.id) ?? 0, y = memory.lastHeard(b.id) ?? 0
                if x != y { return x < y }
                if a.isAnywhere != b.isAnywhere { return b.isAnywhere }
                return a.isAnywhere ? a.id < b.id : Geo.distance(a.coordinate, c) < Geo.distance(b.coordinate, c)
            }
    }
    static func canTell(_ s: Story, categories: Set<StoryCategory>, memory: StoryMemory, daylight: Bool, month: Int, course: Double?) -> Bool {
        guard categories.contains(s.category), memory.ratings[s.id] != .never else { return false }
        if s.visible && !daylight { return false }
        if let m = s.months, !m.contains(month) { return false }
        if let hs = s.headings, let c = course, !hs.contains(where: { abs(Geo.angleDiff(from: $0, to: c)) <= 60 }) { return false }
        return true
    }
    /// Quality, variety, hearts. Our own checked stories come before Wikipedia's opening lines.
    static func appeal(_ s: Story, last: StoryCategory?, memory: StoryMemory) -> Double {
        var x = s.quality * 2
        if let last { x += s.category == last ? -0.6 : 0.3 }
        if memory.ratings[s.id] == .loved { x += 0.3 }
        if s.kind == .crossing { x -= 0.5 }
        if s.isWikipedia { x -= 0.6 }
        return x
    }
}
