import CallKit
import CoreLocation
import Foundation
import NavCore
import Observation

/// Is the phone on a call? Stories wait until it's over.
@MainActor
enum CallWatch {
    private static let observer = CXCallObserver()
    static var onCall: Bool { observer.calls.contains { !$0.hasEnded } }
}

/// Just Ride: no destination. He tells stories about what's near and coming up, with the screen off if you like.
@MainActor
@Observable
final class JustRide {
    private(set) var nowPlaying: Story?
    private(set) var isQuiet = false
    private(set) var railLine: String?

    @ObservationIgnored private var director: RideDirector
    @ObservationIgnored private let player = StoryPlayer()
    @ObservationIgnored private let store: StoryStore
    @ObservationIgnored private let pack: VoicePackStore
    @ObservationIgnored private var matcher: RailMatcher
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var fix: CLLocation?
    @ObservationIgnored private var lastWant = 0.0
    @ObservationIgnored private var ended = false
    /// Ten minutes without moving.
    @ObservationIgnored var onStop: (() -> Void)?

    init(store: StoryStore, pack: VoicePackStore, at here: CLLocation?) {
        self.store = store; self.pack = pack; fix = here
        director = RideDirector(stories: store.stories(mode: "ride"), memory: store.memory, durations: store.durations(pack))
        matcher = RailMatcher(lines: store.railLines)
        applySettings()
        player.onSentence = { [weak self] i in self?.director.sentenceStarted(i, at: StoryTrip.now) }
        player.onFinished = { [weak self] in self?.director.playbackFinished(at: StoryTrip.now); self?.nowPlaying = nil }
        player.onInterrupted = { [weak self] in self?.director.interrupted(at: StoryTrip.now); self?.nowPlaying = nil }
        player.onMeasured = { [weak store] w, s in store?.recordSentence(words: w, seconds: s) }
        // A clock of its own: underground there are no fixes to run on.
        clock = Task { [weak self] in
            while !Task.isCancelled { self?.tick(); try? await Task.sleep(for: .seconds(2)) }
        }
    }

    func applySettings() {
        director.config.level = isQuiet ? .off : store.level
        director.config.categories = store.categories
        tick()
    }

    func add(_ list: [Story]) { director.add(list) }

    func moved(to l: CLLocation) {
        fix = l
        matcher.add(Coordinate(l.coordinate), accuracy: l.horizontalAccuracy)
        if railLine != matcher.match?.line.name {
            railLine = matcher.match?.line.name
            DebugLog.shared.write("just ride: \(railLine.map { "on the \($0)" } ?? "not on a known rail line")")
        }
    }

    private func tick() {
        guard !ended else { return }
        guard let l = fix else { store.note(.noSignal, detail: "Waiting for your location."); return }
        let c = Coordinate(l.coordinate), now = StoryTrip.now, course = l.course >= 0 && l.speed > 1 ? l.course : nil
        if now - lastWant > 15 {
            lastWant = now
            store.wiki.want(WikiCell.ahead(of: c, course: course, reach: max(12_000, max(0, l.speed) * 2400)))
            store.prepareRide(around: c)
            director.durations = store.durations(pack)   // new recordings may have arrived
        }
        if CallWatch.onCall && !director.isPlaying { store.note(.onCall); return }
        let t = RideTick(time: now, coordinate: c, fixAge: max(0, Date().timeIntervalSince(l.timestamp)), accuracy: l.horizontalAccuracy, speed: max(0, l.speed),
                         course: course, daylight: Sun.isDaylight(at: Date(), c), month: Calendar.current.component(.month, from: Date()), rail: matcher.match)
        for cmd in director.tick(t) {
            switch cmd {
            case .play(let p):
                nowPlaying = p.story
                store.told(p.story)
                player.play(p, clips: store.clips(pack), folder: store.clipFolder(pack))
            case .fadeOut: player.fadeOut(); nowPlaying = nil
            case .stopNow: player.stop(); nowPlaying = nil
            }
        }
        store.note(isQuiet ? .quietTrip : director.quiet)
        if director.shouldStop { onStop?() }
    }

    func skip() { _ = director.skip(at: StoryTrip.now); player.stop(); nowPlaying = nil }

    func toggleQuiet() {
        isQuiet.toggle()
        if isQuiet { skip() }
        applySettings()
    }

    /// Ends the ride, saves what was heard, and returns it for a route that takes over.
    @discardableResult
    func end() -> StoryCarry {
        guard !ended else { return director.carry }
        ended = true
        clock?.cancel()
        player.stop(); nowPlaying = nil
        store.rideEnded(director.carry)
        return director.carry
    }
}
