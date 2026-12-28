import CoreLocation
import NavCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Driving: the small story card

/// Title and source only, with two large buttons. Nothing to read while driving.
struct StoryCard: View {
    let story: Story
    let onSkip: () -> Void
    let onQuiet: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            // Large text: the title gets the whole width (up to three lines), the buttons sit under it.
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(story.title).font(.headline).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)   // the driving stack is short on height: keep every line
                    .accessibilityLabel("Story: \(story.title)")
                HStack(spacing: Theme.Space.l) { skip; quiet; Spacer(minLength: 0) }
            }
            .padding(.horizontal, Theme.Space.l).padding(.top, Theme.Space.m)
            .glassSurface(in: CardShape(), interactive: true)
        } else {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "text.book.closed.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(story.title).font(.headline).lineLimit(1)
                    Text(story.sources.first?.title ?? story.area)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Story: \(story.title)")
                Spacer(minLength: 0)
                skip
                quiet
            }
            .padding(.leading, Theme.Space.l)
            .glassSurface(in: Capsule(), interactive: true)
        }
    }

    private var skip: some View {
        Button(action: onSkip) {
            Image(systemName: "forward.end.fill").font(.title3)
                .frame(width: Theme.drivingTarget, height: Theme.drivingTarget)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Skip story")
    }

    private var quiet: some View {
        Button(action: onQuiet) {
            Image(systemName: "speaker.slash.fill").font(.title3)
                .frame(width: Theme.drivingTarget, height: Theme.drivingTarget)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Quiet for this trip")
    }
}

// MARK: - Settings

struct BetaBadge: View {
    var body: some View {
        Text("Beta").font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
            .accessibilityLabel("beta")
    }
}

struct StoriesSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmClear = false

    var body: some View {
        let store = model.stories
        Form { Section {
            Picker("Stories", selection: Binding(get: { store.level }, set: { store.level = $0 })) {
                Text("Off").tag(StoryLevel.off)
                Text("Some").tag(StoryLevel.some)
                Text("More").tag(StoryLevel.more)
            }
            .pickerStyle(.segmented)
            if store.isOn {
                NavigationLink("Topics", value: SettingsPage.storyTopics)
                Toggle("On train rides", isOn: Binding(get: { store.onTrains }, set: { store.onTrains = $0 }))
                LabeledContent("Checked stories", value: "\(store.storyCount)")
                if store.libraryCount > 0 { LabeledContent("Library near you", value: "\(store.libraryCount)") }
                if model.voicePack.choice == .deceased {
                    LabeledContent("His recordings", value: store.voices.isDownloading ? "Downloading" : store.voices.bytes == 0 ? "Waiting for Wi-Fi"
                                   : ByteCountFormatter.string(fromByteCount: Int64(store.voices.bytes), countStyle: .file))
                }
                Toggle("His jokes", isOn: Binding(get: { store.jokes }, set: { store.jokes = $0 }))
                Toggle("Stories from Wikipedia", isOn: Binding(get: { store.wiki.isOn }, set: { store.wiki.isOn = $0 }))
            }
            NavigationLink("Why is it quiet?", value: SettingsPage.whyQuiet)
            NavigationLink("Trip Journal", value: SettingsPage.journal)
            NavigationLink("My Stories", value: SettingsPage.myStories)
            ShareLink(item: store.scriptFile()) { Label("Export story lines (for a voice pack)", systemImage: "doc.plaintext") }
                .disabled(store.storyCount == 0)
            Button("Clear listening history", role: .destructive) { confirmClear = true }
                .confirmationDialog("Clear listening history?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear history", role: .destructive) { store.clearHistory() }
                    Button("Also forget hearts and never-agains", role: .destructive) { store.clearHistory(); store.clearRatings() }
                } message: {
                    Text("Stories you've heard can play again. This can't be undone.")
                }
            if let m = store.downloadMessage { Text(m).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text("A soft tone plays before each story. Directions always come first: a story stops for any direction and never starts unless it will end well before the next one. Some leaves at least 3 minutes between stories, More at least 1. \n\nStories from Wikipedia cover everywhere else. To find them, CorpseGPS asks Wikipedia about squares of the map 3 to 7 miles wide: the ones you're in and the ones coming up. Wikipedia sees those squares and your internet address, never your exact position, destination or name. Turn this off and nothing is sent to Wikipedia; the checked stories still work.\n\nIllinois, Indiana and Massachusetts also have a library of Wikipedia stories that downloads by area, so those squares aren't asked about. The facts all come from a source. His jokes are his own, and the Trip Journal marks them as jokes.\n\nStory text: CC BY-SA 4.0, with sources on each story.")
        } }
        .navigationTitle("Stories")
        .toolbar { ToolbarItem(placement: .principal) { HStack(spacing: 6) { Text("Stories").font(.headline); BetaBadge() } } }
    }
}

struct StoryCategoriesView: View {
    @Environment(AppModel.self) private var model

    private static let names: [StoryCategory: String] = [
        .water: "Rivers and water", .industry: "Industry and business", .transport: "Railroads, roads and bridges",
        .land: "Land and nature", .people: "People", .places: "Places and buildings", .sports: "Sports",
        .history: "History", .crossing: "County and river crossings",
    ]

    var body: some View {
        let store = model.stories
        Form {
            ForEach(StoryCategory.allCases, id: \.self) { c in
                Toggle(Self.names[c] ?? c.rawValue, isOn: Binding(
                    get: { store.categories.contains(c) },
                    set: { on in if on { store.categories.insert(c) } else { store.categories.remove(c) } }))
            }
        }
        .navigationTitle("Topics")
    }
}

// MARK: - Why is it quiet?

struct WhyQuietView: View {
    @Environment(AppModel.self) private var model
    @State private var teller = ParkedStoryTeller()
    @State private var last: String?
    @State private var looking = false
    @State private var message: String?

    var body: some View {
        let store = model.stories
        Form {
            Section("Right now") { Text(store.isOn ? store.reason : StoryQuiet.off.plainWords).font(.title3.weight(.semibold)) }
            Section {
                Button {
                    looking = true; message = nil
                    Task { message = await model.tellOneNow(teller, avoiding: last); last = teller.playingID ?? last; looking = false }
                } label: { HStack { Text("Tell me one now"); if looking { Spacer(); ProgressView() } } }
                    .buttonStyle(.primary)
                    .disabled(!model.isParked || model.ride != nil || looking)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } footer: { Text(message ?? "Tells the nearest story while you're parked, to check that the sound works.") }
            Section("Last five decisions") {
                if store.decisions.entries.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(store.decisions.entries) { e in
                    LabeledContent { Text(Date(timeIntervalSince1970: e.time), style: .time) } label: { Text(e.text) }
                }
            }
        }
        .navigationTitle("Why is it quiet?")
        .onDisappear { teller.stop() }
    }
}

// MARK: - Just Ride

/// The whole screen while riding: what he's talking about, and three big buttons.
struct JustRidePanel: View {
    @Environment(AppModel.self) private var model
    let ride: JustRide

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            VStack(spacing: Theme.Space.xs) {
                Text(ride.nowPlaying?.title ?? (ride.isQuiet ? "Quiet" : "Just riding"))
                    .font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2)
                if let s = ride.nowPlaying?.sources.first {
                    Text(ride.nowPlaying?.isWikipedia == true ? "From Wikipedia" : s.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: Theme.Space.m) {
                big("Skip", "forward.end.fill") { ride.skip() }.disabled(ride.nowPlaying == nil).opacity(ride.nowPlaying == nil ? 0.4 : 1)
                big(ride.isQuiet ? "Talk" : "Quiet", ride.isQuiet ? "speaker.wave.2.fill" : "speaker.slash.fill") { ride.toggleQuiet() }
            }
            HStack {
                Button("Where to?") { model.phase = .browsing }.buttonStyle(.secondary)
                Spacer()
                Button("End") { model.endJustRide() }.buttonStyle(.secondary(.red))
            }
        }
        .padding(Theme.Space.l)
        .glassCard()
    }

    private func big(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.title3.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 84)
                .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trip Journal

struct TripJournalView: View {
    @Environment(AppModel.self) private var model
    @State private var teller = ParkedStoryTeller()
    @State private var playing: String?

    var body: some View {
        let store = model.stories
        List {
            if store.journal.isEmpty {
                Text("Stories you hear on a trip show up here afterward.").foregroundStyle(.secondary)
            }
            ForEach(store.journal) { e in
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Text(e.title).font(.headline)
                    Text(e.area).font(.subheadline).foregroundStyle(.secondary)
                    ForEach(e.sources, id: \.url) { s in
                        if let url = URL(string: s.url), !s.url.isEmpty {
                            Link(destination: url) { Label("\(s.title) · \(s.license)", systemImage: "link").font(.footnote) }
                        } else {
                            Text("\(s.title) · \(s.license)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let joke = store.story(id: e.id)?.joke, store.jokes {
                        Text("His own joke, not a fact: \u{201C}\(joke)\u{201D}").font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack(spacing: Theme.Space.m) {
                        rateButton(e.id, .loved, "heart", "heart.fill", "Love")
                        rateButton(e.id, .never, "hand.raised", "hand.raised.fill", "Never again")
                        Spacer()
                        // While parked only: never during a drive.
                        if model.session == nil, let s = store.story(id: e.id) {
                            Button(playing == e.id ? "Stop" : (e.heardLong ? "Hear again" : "Tell me more")) {
                                if playing == e.id { teller.stop(); playing = nil }
                                else { teller.tell(s, store: model.stories, pack: model.voicePack); playing = e.id }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(.vertical, Theme.Space.xs)
            }
        }
        .navigationTitle("Trip Journal")
        .onDisappear { teller.stop() }
    }

    private func rateButton(_ id: String, _ r: StoryMemory.Rating, _ off: String, _ on: String, _ label: String) -> some View {
        let store = model.stories
        let isOn = store.memory.ratings[id] == r
        return Button {
            store.rate(id, isOn ? nil : r)
        } label: {
            Label(label, systemImage: isOn ? on : off).labelStyle(.titleAndIcon).font(.subheadline)
                .frame(minHeight: Theme.minTarget)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - My Stories

struct MyStoriesView: View {
    @Environment(AppModel.self) private var model
    @State private var restoring = false
    @State private var message: String?

    var body: some View {
        let store = model.stories
        List {
            Section {
                if store.myStories.isEmpty {
                    Text("Pin a story to a place: where you grew up, a family farm, a favorite diner. It plays when you drive by. Stories stay on this iPhone.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.myStories) { s in
                    NavigationLink { MyStoryEditor(existing: s) } label: {
                        VStack(alignment: .leading) {
                            Text(s.title).font(.headline)
                            Text(s.from.isEmpty ? "No name" : "From \(s.from)").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in idx.map { store.myStories[$0].id }.forEach(store.deleteMyStory) }
            }
            Section {
                NavigationLink { MyStoryEditor(existing: nil) } label: { Label("New story here", systemImage: "mappin.and.ellipse") }
                    .disabled(!isParked)
                ShareLink(item: store.myStoriesBackup()) { Label("Export backup", systemImage: "square.and.arrow.up") }
                    .disabled(store.myStories.isEmpty)
                Button { restoring = true } label: { Label("Restore from backup", systemImage: "square.and.arrow.down") }
            } footer: {
                Text(isParked ? "A new story is pinned where you are now." : "You can add a story when you're parked.")
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("My Stories")
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.json]) { r in
            if case .success(let url) = r { message = store.restoreMyStories(from: url) }
        }
    }

    /// Parked: no trip running and not moving.
    private var isParked: Bool {
        model.session == nil && (model.location.lastLocation.map { $0.speed < 1 } ?? false)
    }
}

struct MyStoryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let existing: StoryStore.MyStory?
    @State private var title = ""
    @State private var text = ""
    @State private var from = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section("Title") { TextField("The old mill", text: $title) }
            Section {
                TextEditor(text: $text).frame(minHeight: 160)
            } header: { Text("Story") } footer: {
                Text("Type, or tap the microphone on the keyboard to dictate. It's read aloud with a soft tone first, so keep it short.")
            }
            Section("Who it's from") { TextField("Grandma, a friend, you", text: $from) }
            if let problem { Section { Text(problem).foregroundStyle(.red) } }
        }
        .navigationTitle(existing == nil ? "New Story" : "Edit Story")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let c = existing.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) } ?? model.location.lastLocation?.coordinate
                    guard let c else { problem = "Waiting for your location."; return }
                    problem = model.stories.saveMyStory(title: title, text: text, from: from, at: c, editing: existing?.id)
                    if problem == nil { dismiss() }
                }
            }
        }
        .onAppear {
            if let e = existing { title = e.title; text = e.text; from = e.from }
        }
    }
}
