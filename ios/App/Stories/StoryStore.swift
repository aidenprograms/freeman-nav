import CoreLocation
import Foundation
import NavCore
import Observation

/// Stories (Beta): settings, the story files on this phone, listening history, the Trip Journal and My Stories.
/// Listening history stays on the phone. Region files come with the app and from the repo's `story-data` branch (built by
/// .github/workflows/story-data.yml). Elsewhere, WikiStoryService asks Wikipedia about whole squares of the map.
@MainActor
@Observable
final class StoryStore {
    /// More on a new install. An install from before 1.0.16 keeps its setting and is asked once (`shouldAsk`).
    var level: StoryLevel = StoryStore.startingLevel() {
        didSet { UserDefaults.standard.set(level.rawValue, forKey: "storyLevel"); if level != oldValue { onSettings?() } }
    }
    /// Offer Stories once to someone who has the app from before they were on by default.
    private(set) var shouldAsk = UserDefaults.standard.bool(forKey: "askAboutStories")
    func answered(on: Bool) {
        shouldAsk = false
        UserDefaults.standard.set(false, forKey: "askAboutStories")
        if on { level = .more }
    }
    /// The setting changed: whatever trip is running follows at once.
    @ObservationIgnored var onSettings: (() -> Void)?
    /// New stories arrived (a region file or a Wikipedia square).
    @ObservationIgnored var onStories: (([Story]) -> Void)?
    let wiki = WikiStoryService()
    let voices = StoryVoiceStore()
    /// The Deceased's asides, openings and arrivals. Jokes, never facts.
    var jokes: Bool = UserDefaults.standard.object(forKey: "storyJokes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(jokes, forKey: "storyJokes") }
    }
    /// MBTA line shapes, to notice when a ride without a plan is on a train.
    let railLines: [RailLine]

    /// "Why is it quiet?": the reason now and the last five decisions.
    private(set) var reason = "No trip is running. Tap Just Ride or start a route."
    private(set) var decisions = StoryDecisionLog()

    private static func startingLevel() -> StoryLevel {
        let d = UserDefaults.standard
        let set = d.string(forKey: "storyLevel").flatMap(StoryLevel.init(rawValue:))
        if d.object(forKey: "askAboutStories") == nil {
            // First start of a version with Stories on by default. The old log's name marks an older install.
            let older = FileManager.default.fileExists(atPath: DebugLog.oldURL.path)
            d.set(older && (set ?? .off) == .off, forKey: "askAboutStories")
            if set == nil { d.set((older ? StoryLevel.off : .more).rawValue, forKey: "storyLevel"); return older ? .off : .more }
        }
        return set ?? .more
    }
    var categories: Set<StoryCategory> = StoryStore.loadCategories() {
        didSet { UserDefaults.standard.set(categories.map(\.rawValue).sorted(), forKey: "storyCategories"); onSettings?() }
    }
    /// Stories on train rides (Amtrak and other rail legs of a transit trip).
    var onTrains: Bool = UserDefaults.standard.object(forKey: "storiesOnTrains") as? Bool ?? true {
        didSet { UserDefaults.standard.set(onTrains, forKey: "storiesOnTrains") }
    }

    private(set) var memory: StoryMemory
    /// The last trip's stories, for the Trip Journal.
    private(set) var journal: [JournalEntry]
    private(set) var myStories: [MyStory]
    /// Downloaded region files, by region id.
    private(set) var regions: [String: StoryRegionFile] = [:]
    private(set) var manifest: StoryManifest?
    private(set) var downloadMessage: String?
    /// How fast Apple's voice speaks on this phone, learned from finished sentences.
    private(set) var rate: SpeechRateMeter

    struct JournalEntry: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var area: String
        var sources: [StorySource]
        var date: Date
        var heardLong: Bool
    }

    struct MyStory: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var text: String
        var from: String
        var lat: Double
        var lon: Double
        var created: Date

        /// As a Story the director can tell. Kept short-ish: the director times it like any other.
        var story: Story {
            let sentences = StoryText.sentences(text)
            return Story(id: id, kind: .story, title: title, area: "My Stories", lat: lat, lon: lon, radius: 400,
                         category: .people, long: sentences, short: sentences,
                         sources: [StorySource(title: from.isEmpty ? "My Stories" : "From \(from)", url: "", license: "Yours, on this iPhone")],
                         quality: 0.8, mode: "any")
        }
    }

    init() {
        memory = Self.read(StoryMemory.self, "memory.json") ?? StoryMemory()
        journal = Self.read([JournalEntry].self, "journal.json") ?? []
        myStories = Self.read([MyStory].self, "my-stories.json") ?? []
        rate = (UserDefaults.standard.data(forKey: "storySpeechRate")).flatMap { try? JSONDecoder().decode(SpeechRateMeter.self, from: $0) } ?? SpeechRateMeter()
        railLines = Bundle.main.url(forResource: "rail-lines", withExtension: "json").flatMap { try? RailLine.decode(Data(contentsOf: $0)) } ?? []
        // The checked stories come with the app, so they work with no download at all; newer files replace them.
        for f in Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: "dist") ?? [] where f.lastPathComponent != "manifest.json" {
            if let r = try? JSONDecoder().decode(StoryRegionFile.self, from: Data(contentsOf: f)) { regions[r.region] = r }
        }
        for f in (try? FileManager.default.contentsOfDirectory(at: Self.regionDir, includingPropertiesForKeys: nil)) ?? []
        where f.pathExtension == "json" && f.lastPathComponent != "manifest.json" {
            if let r = try? JSONDecoder().decode(StoryRegionFile.self, from: Data(contentsOf: f)), r.built >= regions[r.region]?.built ?? "" { regions[r.region] = r }
        }
        manifest = (try? Data(contentsOf: Self.regionDir.appendingPathComponent("manifest.json")))
            .flatMap { try? JSONDecoder().decode(StoryManifest.self, from: $0) }
        wiki.covered = WikiStories.covered(by: regions.values.flatMap(\.stories))
        wiki.inLibrary = { [weak self] cell in
            let c = cell.center
            return self?.regions.values.contains { $0.region.hasPrefix("lib-") && $0.bbox.count == 4
                && c.lat >= $0.bbox[0] && c.lat <= $0.bbox[2] && c.lon >= $0.bbox[1] && c.lon <= $0.bbox[3] } ?? false
        }
        wiki.onStories = { [weak self] list in self?.onStories?(list) }
    }

    // MARK: Why is it quiet?

    /// Records why he's quiet (or that he's talking). Changes go to the debug log.
    func note(_ q: StoryQuiet, detail: String? = nil) {
        var q = q
        // Nothing nearby, but maybe only because the download isn't here.
        if q == .nothingNearby, wiki.isOn { if wiki.state == .offline { q = .noSignal } else if wiki.state == .loading { q = .noDownload } }
        let text = detail ?? q.plainWords
        if reason != text { reason = text }
        if q != .speaking, decisions.note(text, at: Date().timeIntervalSince1970) { DebugLog.shared.write("stories quiet: \(q.rawValue): \(text)") }
    }
    func told(_ s: Story) {
        decisions.note("Told: \(s.title)", at: Date().timeIntervalSince1970)
        DebugLog.shared.write("story: \(s.id) \(s.title)")
    }
    func noTrip() { reason = isOn ? "No trip is running. Tap Just Ride or start a route." : StoryQuiet.off.plainWords }

    var isOn: Bool { level != .off }
    var storyCount: Int { regions.values.filter { !$0.region.hasPrefix("lib-") }.reduce(0) { $0 + $1.stories.filter { $0.kind == .story }.count } }

    // MARK: Files

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Stories", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static var regionDir: URL {
        let d = dir.appendingPathComponent("regions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static func read<T: Decodable>(_ t: T.Type, _ name: String) -> T? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func write<T: Encodable>(_ v: T, _ name: String) {
        if let d = try? JSONEncoder().encode(v) { try? d.write(to: dir.appendingPathComponent(name), options: .atomic) }
    }
    private static func loadCategories() -> Set<StoryCategory> {
        guard let raw = UserDefaults.standard.array(forKey: "storyCategories") as? [String] else { return Set(StoryCategory.allCases) }
        return Set(raw.compactMap(StoryCategory.init(rawValue:)))
    }

    static var base: URL? {
        BuildConfig.gitHubRepo.flatMap { URL(string: "https://raw.githubusercontent.com/\($0)/story-data/") }
    }

    /// Downloads the regions a route passes through (once; refreshed when the published file changes).
    /// Also asks for the Wikipedia squares along the first 60 km.
    func prepare(for line: Polyline) async {
        guard isOn else { return }
        // The library first: Wikipedia is asked only about squares it doesn't cover.
        await loadRegions(near: line.points)
        wiki.want(WikiCell.along(line, to: 60_000))
    }

    /// Just Ride: the regions within about 25 miles, checked again every 10 miles or half hour.
    func prepareRide(around c: Coordinate) {
        if let last = lastRide, Geo.distance(last.at, c) < 16_000, Date().timeIntervalSince(last.time) < 1800 { return }
        lastRide = (c, Date())
        let near = [Coordinate(lat: c.lat - 0.36, lon: c.lon - 0.47), Coordinate(lat: c.lat + 0.36, lon: c.lon + 0.47)]
        Task { await loadRegions(near: near) }
    }
    /// At launch: the regions around here, so they (and his recordings, on Wi-Fi) are on the phone before a trip.
    func atLaunch(near c: Coordinate?) {
        guard isOn else { return }
        if usesOwnVoice { voices.refresh() }
        if let c { prepareRide(around: c) }
    }
    @ObservationIgnored private var lastRide: (at: Coordinate, time: Date)?

    /// Only the region list and region files are fetched; which part of a region the trip uses stays on the phone.
    private func loadRegions(near points: [Coordinate]) async {
        guard isOn, let base = Self.base else { return }
        if let (d, _) = try? await TransitClient.shared.get(base.appendingPathComponent("manifest.json")),
           let m = try? JSONDecoder().decode(StoryManifest.self, from: d) {
            manifest = m
            try? d.write(to: Self.regionDir.appendingPathComponent("manifest.json"), options: .atomic)
        }
        guard let m = manifest else { downloadMessage = "Stories aren't downloaded yet. They need a connection once."; return }
        let box = points.reduce(into: (minLat: 90.0, minLon: 180.0, maxLat: -90.0, maxLon: -180.0)) {
            $0.minLat = min($0.minLat, $1.lat); $0.maxLat = max($0.maxLat, $1.lat)
            $0.minLon = min($0.minLon, $1.lon); $0.maxLon = max($0.maxLon, $1.lon)
        }
        var failed = 0
        let hit = m.regions.filter { r in r.bbox.count == 4 && r.bbox[0] <= box.maxLat && r.bbox[2] >= box.minLat && r.bbox[1] <= box.maxLon && r.bbox[3] >= box.minLon }
        // A long route's box can cover half a state: keep the regions the points themselves come near.
            .filter { r in points.count <= 2 || points.contains { $0.lat >= r.bbox[0] - 0.05 && $0.lat <= r.bbox[2] + 0.05 && $0.lon >= r.bbox[1] - 0.05 && $0.lon <= r.bbox[3] + 0.05 } }
        if usesOwnVoice { voices.want(hit.map(\.id)) }
        for r in hit {
            if regions[r.id]?.built == r.built { continue }
            do {
                let (d, _) = try await TransitClient.shared.get(base.appendingPathComponent("\(r.id).json"))
                let file = try JSONDecoder().decode(StoryRegionFile.self, from: d)
                // Never trust a file that would put a direction-like word in a driving story.
                let clean = StoryRegionFile(v: file.v, region: file.region, built: file.built, bbox: file.bbox, license: file.license,
                                            stories: file.stories.filter { StoryText.problems($0).isEmpty })
                regions[r.id] = clean
                onStories?(clean.stories)
                try? JSONEncoder().encode(clean).write(to: Self.regionDir.appendingPathComponent("\(r.id).json"), options: .atomic)
            } catch {
                failed += 1
            }
        }
        downloadMessage = failed > 0 ? "Some story areas couldn't download; the ones already on this iPhone still work." : nil
    }

    /// Every story the director may use for a trip: downloaded regions, plus My Stories.
    func stories(mode: String) -> [Story] {
        var out = regions.values.flatMap(\.stories)
        if !jokes {
            out.removeAll(where: \.isAnywhere)
            for i in out.indices { out[i].joke = nil }
        }
        if mode != "rail" { out += myStories.map(\.story) }
        // The library's copy of an article (same id) wins over the one made on the phone.
        if wiki.isOn { let have = Set(out.map(\.id)); out += wiki.known.values.filter { !have.contains($0.id) } }
        return out
    }

    // MARK: Whose voice

    /// Set by the app: The Deceased is the narrator, so his recordings are worth downloading.
    @ObservationIgnored var narrator: VoicePackStore?
    private var usesOwnVoice: Bool { narrator?.choice == .deceased }

    func clips(_ pack: VoicePackStore) -> StoryClips {
        switch pack.choice {
        case .deceased: return StoryClips(byText: voices.clips)
        case .imported: return pack.manifest?.storyClips ?? .none
        case .iPhone: return .none
        }
    }
    func clipFolder(_ pack: VoicePackStore) -> URL { pack.choice == .deceased ? StoryVoiceStore.folder : pack.folderURL }
    var libraryCount: Int { regions.values.filter { $0.region.hasPrefix("lib-") }.reduce(0) { $0 + $1.stories.count } }
    func durations(_ pack: VoicePackStore) -> any StoryDurations { RecordedStoryDurations(clips: clips(pack), fallback: rate.estimate) }

    // MARK: Memory and journal

    func rideEnded(_ c: StoryCarry) { tripEnded(memory: c.memory, heard: c.heard.compactMap { id in story(id: id).map { ($0, true) } }) }

    func tripEnded(memory m: StoryMemory, heard: [(story: Story, long: Bool)]) {
        memory = m
        Self.write(memory, "memory.json")
        noTrip()
        let heard = heard.filter { !$0.story.isAnywhere }
        guard !heard.isEmpty else { return }
        journal = heard.map { JournalEntry(id: $0.story.id, title: $0.story.title, area: $0.story.area, sources: $0.story.sources,
                                           date: Date(), heardLong: $0.long) }
        Self.write(journal, "journal.json")
    }

    func rate(_ id: String, _ r: StoryMemory.Rating?) {
        memory.ratings[id] = r
        Self.write(memory, "memory.json")
    }

    func clearHistory() {
        let ratings = memory.ratings
        memory = StoryMemory()
        memory.ratings = ratings
        journal = []
        Self.write(memory, "memory.json")
        Self.write(journal, "journal.json")
    }

    func clearRatings() {
        memory.ratings = [:]
        Self.write(memory, "memory.json")
    }

    func recordSentence(words: Int, seconds: Double) {
        rate.record(words: words, seconds: seconds)
        if let d = try? JSONEncoder().encode(rate) { UserDefaults.standard.set(d, forKey: "storySpeechRate") }
    }

    func story(id: String) -> Story? {
        regions.values.lazy.flatMap(\.stories).first { $0.id == id } ?? myStories.first { $0.id == id }?.story ?? wiki.known[id]
    }

    #if DEBUG
    /// Screenshots only.
    func demo(journal entries: [Story], myStory: (String, String, String, CLLocationCoordinate2D)?) {
        journal = entries.map { JournalEntry(id: $0.id, title: $0.title, area: $0.area, sources: $0.sources, date: Date(), heardLong: false) }
        if let first = entries.first { memory.ratings[first.id] = .loved }
        if let m = myStory, myStories.isEmpty { _ = saveMyStory(title: m.0, text: m.1, from: m.2, at: m.3) }
    }
    #endif

    // MARK: My Stories

    /// Saves a story pinned at `c`. Returns a reason it can't be saved, or nil.
    func saveMyStory(title: String, text: String, from: String, at c: CLLocationCoordinate2D, editing id: String? = nil) -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines), body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !body.isEmpty else { return "Give it a title and a story." }
        let words = StoryText.directionWords(in: t + " " + body)
        if !words.isEmpty {
            return "Stories can't use words that sound like directions (\(Set(words.map { $0.lowercased() }).sorted().joined(separator: ", "))). Please reword."
        }
        let s = MyStory(id: id ?? "mine-\(UUID().uuidString.prefix(8).lowercased())", title: t, text: body, from: from.trimmingCharacters(in: .whitespaces),
                        lat: c.latitude, lon: c.longitude, created: Date())
        if let i = myStories.firstIndex(where: { $0.id == s.id }) { myStories[i] = s } else { myStories.append(s) }
        Self.write(myStories, "my-stories.json")
        return nil
    }

    func deleteMyStory(_ id: String) {
        myStories.removeAll { $0.id == id }
        Self.write(myStories, "my-stories.json")
    }

    /// A backup file of My Stories, for the share sheet (Files, AirDrop). It stays on this iPhone until shared.
    func myStoriesBackup() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("My Stories.json")
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        try? e.encode(myStories).write(to: url, options: .atomic)
        return url
    }

    /// Adds stories from a backup; ones already here (same id) are kept as they are.
    func restoreMyStories(from url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let list = try? d.decode([MyStory].self, from: data) else {
            return "That file isn't a My Stories backup."
        }
        var added = 0
        for s in list where !myStories.contains(where: { $0.id == s.id }) && StoryText.directionWords(in: s.title + " " + s.text).isEmpty {
            myStories.append(s); added += 1
        }
        Self.write(myStories, "my-stories.json")
        return "Added \(added) of \(list.count) stories."
    }

    /// The recording script: every downloaded story line with its voice-pack ID.
    func scriptFile() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-lines.txt")
        try? StoryScript.export(regions.values.sorted { $0.region < $1.region }).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
