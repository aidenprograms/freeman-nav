import CoreLocation
import Foundation
import NavCore
import Observation

/// Stories for one drive or train ride: owns the StoryDirector and the player, feeds the director from
/// guidance's read-only prediction, and carries out its commands. Guidance never waits for or hears from this.
@MainActor
@Observable
final class StoryTrip {
    /// What's playing, for the small card (title and source only; nothing to read while driving).
    private(set) var nowPlaying: Story?
    /// Quiet for this trip: no more stories until the next trip.
    private(set) var quietForTrip = false
    let isTrain: Bool

    @ObservationIgnored private var director: StoryDirector
    @ObservationIgnored private let player: StoryPlayer
    @ObservationIgnored private let store: StoryStore
    @ObservationIgnored private let pack: VoicePackStore
    /// Unix seconds until which a direction is being spoken (estimated from its clip or text length).
    @ObservationIgnored private var directionBusyUntil = 0.0
    @ObservationIgnored private var heardVersions: [String: StoryVersion] = [:]
    @ObservationIgnored private var line: Polyline?
    @ObservationIgnored private var lastAlong = 0.0
    @ObservationIgnored private var ended = false

    @ObservationIgnored private let midTrip: Bool
    @ObservationIgnored private var timetable: TimetablePosition?
    @ObservationIgnored private var lastWant = 0.0

    /// `midTrip`: Stories were just turned on, or this route took over from Just Ride (`carry`).
    init(store: StoryStore, pack: VoicePackStore, train: Bool, midTrip: Bool = false, carry: StoryCarry? = nil) {
        self.midTrip = midTrip
        self.store = store
        self.pack = pack
        self.isTrain = train
        var config = StoryConfig()
        config.level = store.level
        config.categories = store.categories
        config.mode = train ? "rail" : "road"
        if train { config.gap = 120 }
        director = StoryDirector(stories: store.stories(mode: config.mode), memory: store.memory, config: config,
                                 durations: store.durations(pack))
        player = StoryPlayer()
        if let carry { director.take(carry) }
        player.onSentence = { [weak self] i in self?.director.sentenceStarted(i, at: Self.now) }
        player.onFinished = { [weak self] in
            guard let self else { return }
            self.director.playbackFinished(at: Self.now)
            self.nowPlaying = nil
        }
        player.onInterrupted = { [weak self] in
            guard let self else { return }
            // A call or Siri: pause exactly as a direction would; it may resume later if it fits.
            _ = self.director.directionStarting(at: Self.now, along: self.lastAlong)
            self.nowPlaying = nil
        }
        player.onMeasured = { [weak store] w, s in store?.recordSentence(words: w, seconds: s) }
    }

    static var now: Double { Date().timeIntervalSince1970 }

    #if DEBUG
    /// Screenshots only: show the card for a story without playing it.
    func demo(nowPlaying s: Story) { nowPlaying = s }
    #endif

    /// The route (again after every reroute). `destination` picks the arrival line.
    func setRoute(_ l: Polyline, destination: Coordinate?) {
        let first = line == nil
        line = l
        defer { if first && midTrip { director.joinMidTrip(at: Self.now) } }
        if let first = l.points.first { director.setStart(first) }
        director.setRoute(l, destination: destination, at: Self.now)
    }

    func add(_ list: [Story]) { if let line { director.add(list, on: line) } }

    /// The setting changed during the trip.
    func applySettings() {
        quietForTrip = false
        director.config.level = store.level
        director.config.categories = store.categories
        if store.level == .off { player.stop(); nowPlaying = nil; run(director.skip(at: Self.now)) }
    }

    /// Keeps the next 60 km of Wikipedia squares on the phone.
    private func fetchAhead() {
        guard let line, Self.now - lastWant > 30 else { return }
        lastWant = Self.now
        director.durations = store.durations(pack)   // new recordings may have arrived
        store.wiki.want(WikiCell.along(line, from: lastAlong, to: lastAlong + 60_000))
    }

    /// Before a direction is spoken: stop the story at once. Directions always win.
    func directionStarting(seconds: Double, along: Double) {
        directionBusyUntil = max(directionBusyUntil, Self.now + seconds)
        run(director.directionStarting(at: Self.now, along: along))
        if player.isPlaying { player.stop(); nowPlaying = nil }
    }

    /// Every location fix while driving.
    func tick(engine: GuidanceEngine, location: CLLocation) {
        lastAlong = engine.state.distanceAlong
        fetchAhead()
        if CallWatch.onCall && !director.isPlaying { store.note(.onCall); return }
        let c = Coordinate(location.coordinate)
        let t = StoryTick(time: Self.now, along: engine.state.distanceAlong, speed: engine.state.speed,
                          course: location.course >= 0 ? location.course : nil, window: engine.storyWindow(),
                          remainingTime: engine.state.remainingTime, daylight: Sun.isDaylight(at: Date(), c),
                          month: Calendar.current.component(.month, from: Date()), directionSpeaking: Self.now < directionBusyUntil)
        run(director.tick(t))
    }

    /// Every two seconds on a train or subway, with or without GPS: the same engine on the train's own line, with
    /// position from the timetable and live times when there are no fixes (tunnels).
    func tickTrain(leg: TransitLeg, location: CLLocation?) {
        let date = Date()
        if timetable == nil { timetable = TimetablePosition(leg: leg, now: date) } else { timetable!.refresh(leg, now: date) }
        guard timetable != nil else { return }
        let p = timetable!.position(at: Self.now, fix: location.map { Coordinate($0.coordinate) }, fixAge: location.map { date.timeIntervalSince($0.timestamp) } ?? 999,
                                    accuracy: location?.horizontalAccuracy ?? 999, speed: location?.speed ?? 0)
        if p.estimated != isEstimating { isEstimating = p.estimated; DebugLog.shared.write("train position: \(p.estimated ? "timetable" : "GPS")") }
        lastAlong = p.along
        fetchAhead()
        if CallWatch.onCall && !director.isPlaying { store.note(.onCall); return }
        let window = StoryGuidanceWindow(nextDirectionIn: nil, nextManeuverIn: nil, nextManeuverComplex: false, upcomingStep: 0, isOffRoute: false)
        run(director.tick(StoryTick(time: Self.now, along: p.along, speed: p.speed, course: nil, window: window, remainingTime: max(0, timetable!.arrival - Self.now),
                                    daylight: Sun.isDaylight(at: date, timetable!.line.coordinate(at: p.along)),
                                    month: Calendar.current.component(.month, from: date), directionSpeaking: false)))
    }
    @ObservationIgnored private var isEstimating = false

    /// After the last direction: the arrival line, once "you have arrived" has finished.
    func arrived() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.ended else { return }
            // Still saying "you have arrived": check again in a moment.
            if Self.now < self.directionBusyUntil + 0.5 { self.arrived(); return }
            self.run(self.director.arrived(at: Self.now))
        }
    }

    var carry: StoryCarry { director.carry }

    func skip() {
        run(director.skip(at: Self.now))
        player.stop()
        nowPlaying = nil
    }

    func quiet() {
        quietForTrip = true
        var c = director.config
        c.level = .off
        director.config = c
        skip()
    }

    /// Ends the trip: saves listening history and the Trip Journal on the phone.
    func end() {
        guard !ended else { return }
        ended = true
        player.stop()
        nowPlaying = nil
        let heard = director.heardThisTrip
        let memory = director.endTrip(at: Self.now)
        store.tripEnded(memory: memory, heard: heard.compactMap { id in
            store.story(id: id).map { ($0, heardVersions[id] == .long) }
        })
    }

    private func run(_ cmds: [StoryCommand]) {
        defer { if !ended { store.note(quietForTrip ? .quietTrip : director.quiet) } }
        for c in cmds where !ended || c == .stopNow {
            switch c {
            case .play(let p):
                guard !quietForTrip || p.story.kind == .arrival else { continue }
                store.told(p.story)
                nowPlaying = p.story.kind == .story || p.story.kind == .crossing ? p.story : nil
                if p.story.kind == .story { heardVersions[p.story.id] = p.version }
                player.play(p, clips: store.clips(pack), folder: store.clipFolder(pack))
            case .fadeOut:
                player.fadeOut()
                nowPlaying = nil
            case .stopNow:
                player.stop()
                nowPlaying = nil
            }
        }
    }
}

/// "Tell me more" after a trip, while parked: the long version of a story from the journal.
@MainActor
final class ParkedStoryTeller {
    private let player = StoryPlayer()
    private(set) var playingID: String?

    func tell(_ s: Story, store: StoryStore, pack: VoicePackStore) {
        player.onFinished = { [weak self] in self?.playingID = nil }
        playingID = s.id
        player.play(StoryPlayback(story: s, version: .long, fromSentence: 0, connector: nil), clips: store.clips(pack), folder: store.clipFolder(pack))
    }

    func stop() { player.stop(); playingID = nil }
}
