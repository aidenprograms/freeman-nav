import Foundation

/// How long each sentence takes in the voice that will say it (voice-pack clip lengths or an estimate).
public protocol StoryDurations: Sendable {
    func durations(_ story: Story, _ version: StoryVersion) -> [Double]
    func duration(of text: String) -> Double
    /// How long the sentence linking `story` to the story `from` takes (0 if it will be skipped).
    func linkDuration(_ story: Story, from: String, text: String) -> Double
}

extension StoryDurations {
    public func linkDuration(_ story: Story, from: String, text: String) -> Double { duration(of: text) }
}

/// Apple-voice estimate. The app replaces `secondsPerWord` with what it has measured on this phone.
public struct EstimatedStoryDurations: StoryDurations {
    public var secondsPerWord: Double
    /// Pause the synthesizer leaves between sentences.
    public var sentenceGap: Double
    public init(secondsPerWord: Double = 0.36, sentenceGap: Double = 0.35) {
        self.secondsPerWord = secondsPerWord; self.sentenceGap = sentenceGap
    }
    public func duration(of text: String) -> Double {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "\u{2014}" }).count
        return 0.3 + Double(words) * secondsPerWord + sentenceGap
    }
    public func durations(_ story: Story, _ version: StoryVersion) -> [Double] { story.sentences(version).map(duration(of:)) }
}

public struct StoryConfig: Sendable {
    public var level: StoryLevel = .off
    public var categories: Set<StoryCategory> = Set(StoryCategory.allCases)
    /// A story starts only if it ends at least this long before the next direction.
    public var finishBeforeDirection = 20.0
    /// Extra room before an exit, merge, roundabout or chained maneuver.
    public var complexExtra = 10.0
    /// While playing: fade out if it would end closer than this to the next direction.
    public var playingMargin = 8.0
    /// Quiet after passing a maneuver (complex ones get double).
    public var afterManeuver = 10.0
    /// No stories in the first and last minute (except the opening and arrival lines).
    public var edgeQuiet = 60.0
    /// Below this speed (m/s, about 50 km/h) only the short version is used.
    public var openRoadSpeed = 14.0
    /// A paused story is dropped if it can't resume within this time.
    public var resumeWindow = 90.0
    public var fadeTime = 1.0
    /// No new story while an exit, merge, keep, roundabout or chained maneuver is this close (seconds).
    public var complexQuiet = 150.0
    /// Quiet after a reroute installs a new route.
    public var rerouteQuiet = 15.0
    /// After this long without a story, the extra-careful quiet before exits and merges shrinks to
    /// `relaxedComplexQuiet`. A story must still end 30 s before the next direction either way.
    public var longSilence = 150.0
    public var relaxedComplexQuiet = 0.0
    /// On roads driven often: the gap between stories once the trip's share of new ones is used up.
    public var frequentRoadGap = 300.0
    /// Quiet between stories, when it isn't the level's own (trains use Just Ride's two minutes).
    public var gap: Double?
    /// "rail" for train mode: no direction rules apply.
    public var mode = "road"
    public init() {}
}

/// A story placed on the current route: where along it the story is told.
public struct PlacedStory: Sendable, Equatable {
    public var story: Story
    /// Meters along the route of the closest point.
    public var along: Double
    /// How far the story's point is from the route.
    public var offset: Double
}

public enum StoryPlacement {
    /// The farthest a story may be told from its place, when nothing closer has come up for a while.
    static func farReach(_ s: Story) -> Double { s.kind == .story && s.headings == nil && !s.visible ? max(s.radius, min(15_000, s.radius * 4)) : s.radius }

    /// Stories whose point lies within reach of the route, sorted by distance along.
    public static func place(_ stories: [Story], on line: Polyline) -> [PlacedStory] {
        guard line.points.count >= 2 else { return [] }
        var out: [PlacedStory] = []
        // Cheap box test first: route bounds grown by the largest radius.
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for p in line.points { minLat = min(minLat, p.lat); maxLat = max(maxLat, p.lat); minLon = min(minLon, p.lon); maxLon = max(maxLon, p.lon) }
        for s in stories where s.kind == .story || s.kind == .crossing {
            let reach = farReach(s)
            let padLat = reach / 111_000, padLon = reach / (111_000 * max(0.2, cos(s.lat * .pi / 180)))
            guard s.lat >= minLat - padLat, s.lat <= maxLat + padLat, s.lon >= minLon - padLon, s.lon <= maxLon + padLon else { continue }
            guard let p = line.project(s.coordinate, window: 0...line.length, course: nil), p.distanceFromLine <= reach else { continue }
            out.append(PlacedStory(story: s, along: p.distanceAlong, offset: p.distanceFromLine))
        }
        return out.sorted { $0.along < $1.along }
    }
}

/// Everything the director needs to know on one tick. Built by the app (or a simulation) from guidance.
public struct StoryTick: Sendable {
    public var time: Double
    public var along: Double
    public var speed: Double
    public var course: Double?
    public var window: StoryGuidanceWindow
    /// Seconds of driving left (guidance's estimate).
    public var remainingTime: Double
    public var daylight: Bool
    public var month: Int
    /// A direction is being spoken right now.
    public var directionSpeaking: Bool
    public init(time: Double, along: Double, speed: Double, course: Double?, window: StoryGuidanceWindow, remainingTime: Double,
                daylight: Bool = true, month: Int = 6, directionSpeaking: Bool = false) {
        self.time = time; self.along = along; self.speed = speed; self.course = course; self.window = window
        self.remainingTime = remainingTime; self.daylight = daylight; self.month = month; self.directionSpeaking = directionSpeaking
    }
}

/// What to play: sentences from `fromSentence` of one version, optionally after a linking sentence.
public struct StoryPlayback: Sendable, Equatable {
    public var story: Story
    public var version: StoryVersion
    public var fromSentence: Int
    public var connector: String?
    /// The story the connector links back to (its voice-pack line is "story.<id>.link.<linkedFrom>").
    public var linkedFrom: String? = nil
    public init(story: Story, version: StoryVersion, fromSentence: Int, connector: String?, linkedFrom: String? = nil) {
        self.story = story; self.version = version; self.fromSentence = fromSentence; self.connector = connector; self.linkedFrom = linkedFrom
    }
    public var sentences: [String] { Array(story.sentences(version).dropFirst(fromSentence)) }
}

public enum StoryCommand: Sendable, Equatable {
    case play(StoryPlayback)
    /// Fade out now (a direction is coming); the story may resume later.
    case fadeOut
    /// Stop immediately: a direction is starting.
    case stopNow
}

/// The Stories timing engine. Pure value type, no clocks or I/O: the app calls `tick` on every fix and reports
/// playback events back. It reads guidance's prediction but never changes guidance.
public struct StoryDirector: Sendable {
    public var config: StoryConfig
    public private(set) var memory: StoryMemory
    public let durations: any StoryDurations

    private var all: [Story]
    private var placed: [PlacedStory] = []
    private var routeCells: [String] = []
    private var budgetNew = Int.max
    private var newThisTrip = 0
    private var startTime: Double?
    private var lastStoryEnd: Double?
    private var lastStoryID: String?
    private var lastCategory: StoryCategory?
    private var lastStep = -1
    private var lastManeuverPassed: Double?
    private var lastManeuverComplex = false
    private var openingDone = false
    private var arrivalStory: Story?
    private var tripHeard: [String] = []
    private var dropped: Set<String> = []
    private var clock = 0.0
    private var lastReroute: Double?

    private struct Playing: Sendable {
        var playback: StoryPlayback
        var durations: [Double]          // for playback.sentences (after fromSentence), connector first if any
        var startedAt: Double
        var sentence = 0                 // index into durations
        var sentenceStartedAt: Double
        var counts: Bool                 // a real story (not opening / arrival) that fills the gap
    }
    private var playing: Playing?
    /// A story faded out for a direction: where to pick it up.
    private var paused: (story: Story, version: StoryVersion, sentence: Int, at: Double, along: Double)?
    public private(set) var quiet: StoryQuiet = .off

    public init(stories: [Story], memory: StoryMemory = StoryMemory(), config: StoryConfig = StoryConfig(),
                durations: any StoryDurations = EstimatedStoryDurations()) {
        self.all = stories; self.memory = memory; self.config = config; self.durations = durations
    }

    public var isPlaying: Bool { playing != nil }
    public var heardThisTrip: [String] { tripHeard }
    public var placedStories: [PlacedStory] { placed }

    // MARK: Route and trip

    /// Call when guidance starts and after every reroute. `destination` picks the arrival line.
    public mutating func setRoute(_ line: Polyline, destination: Coordinate?, at time: Double) {
        placed = StoryPlacement.place(usable(all), on: line)
        if startTime != nil { lastReroute = time }
        if routeCells.isEmpty {
            startTime = startTime ?? time
            routeCells = StoryMemory.signature(of: line)
            // Roads driven often: spread the unheard stories over the next few trips.
            if memory.similarTrips(to: routeCells, now: time) >= 3 {
                let unheard = placed.filter { memory.lastHeard($0.story.id) == nil && $0.story.kind == .story }.count
                budgetNew = max(1, Int((Double(unheard) / 4).rounded(.up)))
            }
        }
        if let d = destination {
            arrivalStory = all.filter { $0.kind == .arrival && Geo.distance($0.coordinate, d) <= $0.radius }
                .min { Geo.distance($0.coordinate, d) < Geo.distance($1.coordinate, d) }
        }
    }

    /// Call when the trip ends; saves the trip to memory and returns the updated memory.
    public mutating func endTrip(at time: Double) -> StoryMemory {
        memory.recordTrip(cells: routeCells, heard: tripHeard, at: time)
        return memory
    }

    public mutating func rate(_ id: String, _ rating: StoryMemory.Rating?) { memory.ratings[id] = rating }

    /// Stories turned on during the trip, or a route started during Just Ride: no opening line, no first-minute quiet.
    public mutating func joinMidTrip(at time: Double) { startTime = time - config.edgeQuiet; openingDone = true }

    /// Continues from Just Ride (or the leg before): nothing already told is told again.
    public mutating func take(_ c: StoryCarry) {
        memory = c.memory; tripHeard = c.heard; lastStoryEnd = c.lastEnd; lastStoryID = c.lastID
    }
    public var carry: StoryCarry { StoryCarry(memory: memory, heard: tripHeard, lastEnd: lastStoryEnd, lastID: lastStoryID) }

    /// New downloads during the trip.
    public mutating func add(_ list: [Story], on line: Polyline) {
        let known = Set(all.map(\.id)), new = list.filter { !known.contains($0.id) }
        guard !new.isEmpty else { return }
        all += new
        placed = (placed + StoryPlacement.place(usable(new), on: line)).sorted { $0.along < $1.along }
    }
    private func usable(_ l: [Story]) -> [Story] { l.filter { config.mode == "rail" ? $0.mode != "road" : $0.mode != "rail" } }

    // MARK: Playback events from the app

    /// A direction is about to be spoken: stop the story now (directions always win).
    public mutating func directionStarting(at time: Double, along: Double) -> [StoryCommand] {
        guard let p = playing else { return [] }
        pause(p, at: time, along: along)
        return [.stopNow]
    }

    /// The player moved to sentence `index` of the current playback (connector counts as sentence 0 when present).
    public mutating func sentenceStarted(_ index: Int, at time: Double) {
        guard var p = playing, index < p.durations.count else { return }
        p.sentence = index; p.sentenceStartedAt = time
        playing = p
    }

    /// The current playback ended on its own.
    public mutating func playbackFinished(at time: Double) {
        guard let p = playing else { return }
        playing = nil
        if p.counts { lastStoryEnd = time }
        finishHeard(p.playback.story, at: time)
    }

    /// The trip arrived: the arrival line may follow the arrival direction.
    public mutating func arrived(at time: Double) -> [StoryCommand] {
        var out: [StoryCommand] = []
        if let p = playing { pause(p, at: time, along: 0); out.append(.stopNow) }
        paused = nil
        guard config.level != .off, let a = arrivalStory, playing == nil else { return out }
        arrivalStory = nil
        out.append(.play(begin(StoryPlayback(story: a, version: .short, fromSentence: 0, connector: nil), at: time, counts: false)))
        return out
    }

    /// Skip: stop and don't come back to this one this trip.
    public mutating func skip(at time: Double) -> [StoryCommand] {
        guard let p = playing else { return [] }
        playing = nil
        dropped.insert(p.playback.story.id)
        if p.counts { lastStoryEnd = time }
        return [.stopNow]
    }

    // MARK: The tick

    public mutating func tick(_ t: StoryTick) -> [StoryCommand] {
        clock = t.time
        if startTime == nil { startTime = t.time }
        // Track maneuvers passed, for the quiet time after each one.
        if t.window.upcomingStep != lastStep {
            if lastStep >= 0 { lastManeuverPassed = t.time }
            lastStep = t.window.upcomingStep
            lastManeuverComplex = t.window.nextManeuverComplex
        }
        guard config.level != .off else {
            quiet = .off
            if let p = playing { pause(p, at: t.time, along: t.along); paused = nil; return [.fadeOut] }
            return []
        }

        // 1. Playing: recheck that it still ends well before the next direction.
        if let p = playing {
            if t.directionSpeaking { pause(p, at: t.time, along: t.along); return [.stopNow] }
            let left = remaining(p, at: t.time)
            if config.mode != "rail" {
                if t.window.isOffRoute { pause(p, at: t.time, along: t.along); quiet = .offRoute; return [.fadeOut] }
                if let next = t.window.nextDirectionIn, left + config.playingMargin > next {
                    pause(p, at: t.time, along: t.along); quiet = .directionSoon; return [.fadeOut]
                }
            }
            return []
        }
        if t.directionSpeaking { quiet = .speaking; return [] }

        let elapsed = t.time - (startTime ?? t.time)

        // 2. Opening line, once, early in the drive.
        if !openingDone {
            if elapsed > 45 { openingDone = true }
            else if elapsed >= 4, let o = openingStory(), fits(o, .short, from: 0, t, ignoreEdges: true) {
                openingDone = true
                return [.play(begin(StoryPlayback(story: o, version: .short, fromSentence: 0, connector: nil), at: t.time, counts: false))]
            }
        }

        // 3. Quiet rules.
        if config.mode != "rail" {
            if t.window.isOffRoute { quiet = .offRoute; return [] }
            if let passed = lastManeuverPassed, t.time - passed < config.afterManeuver * (lastManeuverComplex ? 2 : 1) {
                quiet = .nearManeuver; return []
            }
            if let r = lastReroute, t.time - r < config.rerouteQuiet { quiet = .offRoute; return [] }
            if t.window.nextManeuverComplex, let m = t.window.nextManeuverIn,
               m < (t.time - (lastStoryEnd ?? startTime ?? t.time) > config.longSilence ? config.relaxedComplexQuiet : config.complexQuiet) {
                quiet = .nearManeuver; return []
            }
        }
        if elapsed < config.edgeQuiet { quiet = .edge; return [] }

        // 4. Resume a story a direction interrupted.
        if let pz = paused {
            if t.time - pz.at > config.resumeWindow || pz.sentence >= pz.story.sentences(pz.version).count {
                paused = nil
            } else if fits(pz.story, pz.version, from: pz.sentence, t, ignoreEdges: false) {
                paused = nil
                return [.play(begin(StoryPlayback(story: pz.story, version: pz.version, fromSentence: pz.sentence, connector: nil),
                                    at: t.time, counts: true))]
            } else {
                quiet = .directionSoon; return []
            }
        }

        // 5. The gap between stories.
        if let end = lastStoryEnd, t.time - end < (config.gap ?? config.level.gap) { quiet = .gap; return [] }

        // 6. Pick the best story for this spot that fits.
        if newThisTrip >= budgetNew, let end = lastStoryEnd, t.time - end < config.frequentRoadGap { quiet = .budget; return [] }
        let open = t.speed >= config.openRoadSpeed && !(t.window.nextManeuverIn.map { $0 < 90 } ?? false)
        var choices: [(PlacedStory, StoryVersion, Double)] = []
        let near = candidates(t)
        for c in near {
            let versions: [StoryVersion] = open ? [.long, .short] : [.short]
            for v in versions where fits(c.story, v, from: 0, t, ignoreEdges: false, connector: connector(for: c.story)) {
                choices.append((c, v, score(c, t)))
                break
            }
        }
        guard let best = choices.max(by: { $0.2 < $1.2 }) else {
            quiet = near.isEmpty ? .nothingNearby : .directionSoon
            return []
        }
        let story = best.0.story
        newThisTrip += memory.lastHeard(story.id) == nil ? 1 : 0
        return [.play(begin(StoryPlayback(story: story, version: best.1, fromSentence: 0, connector: connector(for: story),
                                          linkedFrom: connector(for: story) == nil ? nil : lastStoryID),
                            at: t.time, counts: true))]
    }

    // MARK: Helpers

    /// The opening line of the area the drive starts in (closest one whose radius covers the start).
    private func openingStory() -> Story? {
        guard let start = startCoordinate else { return nil }
        return all.filter { $0.kind == .opening && Geo.distance($0.coordinate, start) <= $0.radius }
            .min { Geo.distance($0.coordinate, start) < Geo.distance($1.coordinate, start) }
    }

    /// Where the drive starts: opening lines are chosen by it.
    public mutating func setStart(_ c: Coordinate) { startCoordinate = c }
    private var startCoordinate: Coordinate?

    private func fits(_ s: Story, _ v: StoryVersion, from: Int, _ t: StoryTick, ignoreEdges: Bool, connector: String? = nil) -> Bool {
        let ds = durations.durations(s, v)
        guard from < ds.count else { return false }
        var length = ds.dropFirst(from).reduce(0, +)
        if let c = connector, let last = lastStoryID { length += durations.linkDuration(s, from: last, text: c) }
        if !ignoreEdges, t.remainingTime - length < config.edgeQuiet { return false }
        if config.mode == "rail" { return true }
        let need = length + config.finishBeforeDirection + (t.window.nextManeuverComplex ? config.complexExtra : 0)
        if let next = t.window.nextDirectionIn, next < need { return false }
        return true
    }

    private func candidates(_ t: StoryTick) -> [PlacedStory] {
        // The longer the quiet, the farther he looks.
        let silent = t.time - (lastStoryEnd ?? startTime ?? t.time)
        let widen = silent < config.longSilence ? 1.0 : silent < config.longSilence * 1.5 ? 2 : 4
        let eligible = placed.filter { c in
            let s = c.story
            guard s.kind == .story || s.kind == .crossing else { return false }
            guard !dropped.contains(s.id), !tripHeard.contains(s.id) else { return false }
            // Told on the way to the point and just past it.
            let reach = min(StoryPlacement.farReach(s), s.radius * widen)
            guard c.offset <= reach, t.along >= c.along - reach, t.along <= c.along + reach * 0.4 else { return false }
            return StoryRules.canTell(s, categories: config.categories, memory: memory, daylight: t.daylight, month: t.month, course: t.course)
        }
        return StoryRepeat.allowed(eligible, id: { $0.story.id }, memory: memory, now: t.time)
    }

    private func score(_ c: PlacedStory, _ t: StoryTick) -> Double {
        let s = c.story
        var x = StoryRules.appeal(s, last: lastCategory, memory: memory)
        x += 1 - min(1, abs(t.along - c.along) / max(1, s.radius))      // close to its spot
        if connector(for: s) != nil { x += 1.0 }
        if let h = memory.lastHeard(s.id) { x -= 2 + max(0, 1 - (t.time - h) / (90 * 86400)) }   // repeats last, oldest first
        return x
    }

    private func connector(for s: Story) -> String? {
        let now = clock
        // Only right after the story it links to (within 15 minutes), so the link still makes sense.
        guard let last = lastStoryID, let end = lastStoryEnd, now - end < 900, let line = s.links?[last] else { return nil }
        return line
    }

    private mutating func begin(_ p: StoryPlayback, at time: Double, counts: Bool) -> StoryPlayback {
        var ds = durations.durations(p.story, p.version)
        ds = Array(ds.dropFirst(p.fromSentence))
        if let c = p.connector { ds.insert(p.linkedFrom.map { durations.linkDuration(p.story, from: $0, text: c) } ?? durations.duration(of: c), at: 0) }
        playing = Playing(playback: p, durations: ds, startedAt: time, sentenceStartedAt: time, counts: counts)
        if counts { lastStoryID = p.story.id; lastCategory = p.story.category }
        quiet = .speaking
        return p
    }

    private func remaining(_ p: Playing, at time: Double) -> Double {
        let i = min(p.sentence, p.durations.count - 1)
        let inSentence = max(0, p.durations[i] - (time - p.sentenceStartedAt))
        return inSentence + p.durations.dropFirst(i + 1).reduce(0, +)
    }

    private mutating func pause(_ p: Playing, at time: Double, along: Double) {
        playing = nil
        let hasConnector = p.playback.connector != nil
        let storySentence = p.playback.fromSentence + max(0, p.sentence - (hasConnector ? 1 : 0))
        if p.counts {
            lastStoryEnd = time
            paused = (p.playback.story, p.playback.version, storySentence, time, along)
            // More than half told counts as heard.
            if storySentence * 2 >= p.playback.story.sentences(p.playback.version).count { finishHeard(p.playback.story, at: time) }
        }
    }

    private mutating func finishHeard(_ s: Story, at time: Double) {
        guard !tripHeard.contains(s.id) else { return }
        tripHeard.append(s.id)
        memory.markHeard(s.id, at: time)
    }
}
