import Foundation

/// Runs guidance and Stories together on a simulated audio timeline, the way the app does, and reports
/// every overlap. Guidance is driven exactly as without Stories: the director only reads from it.
public struct StorySimulation {
    public struct Audio: Sendable, Equatable {
        public enum Kind: String, Sendable { case direction, story, fade }
        public var kind: Kind
        public var start: Double
        public var end: Double
        public var text: String
    }
    public struct Report: Sendable {
        public var audio: [Audio] = []
        /// (time, text) of every direction, for the on/off comparison.
        public var directions: [(t: Double, text: String)] = []
        public var played: [(id: String, version: StoryVersion, start: Double, end: Double, resumed: Bool)] = []
        public var overlaps: [String] = []
        public var interrupted = 0            // stopped by a direction nobody predicted (overlap-free, but abrupt)
        public var faded = 0                  // faded early because a direction came closer
        public var arrived = false
        /// When Stories were switched on, if that was during the drive.
        public var storiesFrom = 0.0
        /// Seconds spent quiet, by reason, in stretches of silence past four minutes.
        public var quietTime: [StoryQuiet: Double] = [:]
        public var start = 0.0
        public var end = 0.0
        public var storyCount: Int { played.filter { !$0.resumed }.count }
        /// Longest stretch with no story playing, after the first minute (minutes).
        public var longestSilence: Double {
            var last = max(start + 60, storiesFrom), best = 0.0
            for a in audio where a.kind == .story { best = max(best, a.start - last); last = max(last, a.end) }
            return max(best, end - 60 - last) / 60
        }
    }

    public var fadeTime = 1.0
    public var estimator: any ClipDurationEstimating = DefaultDurationEstimator()

    public init() {}

    /// - Parameters:
    ///   - reroute: called on `.offRoute` with the car's position; return the new route (or nil to keep waiting).
    public func run(route: NavRoute, fixes: [LocationFix], director dir: StoryDirector?, destination: Coordinate? = nil,
                    config: GuidanceConfig = GuidanceConfig(), daylight: Bool = true, month: Int = 6,
                    turnedOnAfter: Double? = nil, reroute: ((Coordinate) -> NavRoute?)? = nil) -> Report {
        var engine = GuidanceEngine(route: route, config: config, estimator: estimator)
        // Stories switched on during the drive: nothing exists until then.
        var director = turnedOnAfter == nil ? dir : nil
        var rep = Report()
        let t0 = fixes.first?.timestamp ?? 0
        rep.start = t0
        var directionBusyUntil = -Double.infinity
        // Current story audio: start, sentence ends, and the playback.
        var story: (p: StoryPlayback, start: Double, ends: [Double], resumed: Bool)?

        func closeStory(at t: Double, _ r: inout Report, fade: Bool) {
            guard let s = story else { return }
            let stop = min(t, s.ends.last ?? t)
            r.audio.append(Audio(kind: .story, start: s.start, end: stop, text: s.p.story.id))
            if fade && stop < (s.ends.last ?? t) { r.audio.append(Audio(kind: .fade, start: stop, end: stop + fadeTime, text: s.p.story.id)) }
            if let i = r.played.lastIndex(where: { $0.id == s.p.story.id && $0.start == s.start }) { r.played[i].end = stop }
            story = nil
        }
        func apply(_ cmds: [StoryCommand], at t: Double, _ r: inout Report, director d: inout StoryDirector?) {
            for c in cmds {
                switch c {
                case .play(let p):
                    var ds = d!.durations.durations(p.story, p.version).dropFirst(p.fromSentence).map { $0 }
                    if let con = p.connector {
                        ds.insert(p.linkedFrom.map { d!.durations.linkDuration(p.story, from: $0, text: con) } ?? d!.durations.duration(of: con), at: 0)
                    }
                    var ends: [Double] = []; var x = t
                    for v in ds { x += v; ends.append(x) }
                    story = (p, t, ends, p.fromSentence > 0)
                    r.played.append((p.story.id, p.version, t, x, p.fromSentence > 0))
                case .fadeOut:
                    r.faded += 1
                    closeStory(at: t, &r, fade: true)
                case .stopNow:
                    closeStory(at: t, &r, fade: false)
                }
            }
        }
        /// Moves story playback forward to time `t`, reporting sentence starts and the end.
        func advance(to t: Double, _ r: inout Report, director d: inout StoryDirector?) {
            guard let s = story, d != nil else { return }
            for (i, e) in s.ends.enumerated() where e <= t {
                if i + 1 < s.ends.count { d!.sentenceStarted(i + 1, at: e) }
            }
            if let last = s.ends.last, last <= t {
                r.audio.append(Audio(kind: .story, start: s.start, end: last, text: s.p.story.id))
                story = nil
                d!.playbackFinished(at: last)
            }
        }
        func speak(_ a: Announcement, at t: Double, along: Double, _ r: inout Report, director d: inout StoryDirector?) {
            if story != nil {
                r.interrupted += 1
                apply(d!.directionStarting(at: t, along: along), at: t, &r, director: &d)
            }
            let start = max(t, directionBusyUntil)      // directions queue behind each other, never behind a story
            let end = start + estimator.duration(of: a.utterance)
            directionBusyUntil = end
            r.audio.append(Audio(kind: .direction, start: start, end: end, text: a.text))
            r.directions.append((t, a.text))
        }

        director?.setStart(fixes.first?.coordinate ?? route.polyline.points[0])
        director?.setRoute(route.polyline, destination: destination ?? route.polyline.points.last, at: t0)
        for e in engine.start(at: t0) { if case .announce(let a) = e { speak(a, at: t0, along: 0, &rep, director: &director) } }
        var pending = turnedOnAfter == nil ? nil : dir
        for f in fixes {
            if let wait = turnedOnAfter, pending != nil, f.timestamp - t0 >= wait, !engine.state.hasArrived {
                director = pending; pending = nil
                director!.setStart(f.coordinate)
                director!.setRoute(engine.route.polyline, destination: destination ?? engine.route.polyline.points.last, at: f.timestamp)
                director!.joinMidTrip(at: f.timestamp)
                rep.storiesFrom = f.timestamp
            }
            advance(to: f.timestamp, &rep, director: &director)
            for e in engine.update(f) {
                switch e {
                case .announce(let a): speak(a, at: f.timestamp, along: engine.state.distanceAlong, &rep, director: &director)
                case .offRoute:
                    if let r = reroute?(f.coordinate) {
                        engine.replaceRoute(r, at: f.timestamp)
                        director?.setRoute(r.polyline, destination: destination ?? r.polyline.points.last, at: f.timestamp)
                    }
                case .arrived:
                    rep.arrived = true
                    if director != nil {
                        let cmds = director!.arrived(at: max(f.timestamp, directionBusyUntil))
                        apply(cmds, at: max(f.timestamp, directionBusyUntil), &rep, director: &director)
                    }
                case .stepAdvanced: break
                }
            }
            if director != nil && !rep.arrived {
                let tick = StoryTick(time: f.timestamp, along: engine.state.distanceAlong, speed: engine.state.speed, course: f.course,
                                     window: engine.storyWindow(), remainingTime: engine.state.remainingTime,
                                     daylight: daylight, month: month, directionSpeaking: f.timestamp < directionBusyUntil)
                apply(director!.tick(tick), at: f.timestamp, &rep, director: &director)
                if story == nil, f.timestamp - (rep.audio.last { $0.kind == .story }?.end ?? t0) > 240 { rep.quietTime[director!.quiet, default: 0] += 1 }
            }
            if rep.arrived && story == nil { rep.end = f.timestamp }
        }
        if let s = story { advance(to: s.ends.last ?? 0, &rep, director: &director) }
        if rep.end == 0 { rep.end = fixes.last?.timestamp ?? t0 }

        // Overlaps: any story or fade sound during a direction.
        let dirs = rep.audio.filter { $0.kind == .direction }
        for a in rep.audio where a.kind != .direction {
            for d in dirs where a.start < d.end - 0.01 && d.start < a.end - 0.01 {
                rep.overlaps.append("\(a.kind.rawValue) \(a.text) \(Int(a.start - t0))-\(Int(a.end - t0)) s overlaps \"\(d.text)\" at \(Int(d.start - t0)) s")
            }
        }
        return rep
    }
}
