import NavCore
import SwiftUI
import UniformTypeIdentifiers

/// Screens inside Settings.
enum SettingsPage: Hashable {
    case recorder, take(String), sideCheck
    case stories, storyTopics, journal, myStories
    case tripCost
    case whyQuiet
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("avoidTolls") private var avoidTolls = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("speedChime") private var speedChime = false

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.settingsPath) {
            Form {
                VoiceSection(pack: model.voicePack, isNavigating: model.session != nil)

                Section {
                    NavigationLink(value: SettingsPage.stories) {
                        LabeledContent {
                            Text(model.stories.level == .off ? "Off" : model.stories.level == .some ? "Some" : "More")
                        } label: {
                            HStack(spacing: 6) { Text("Stories"); BetaBadge() }
                        }
                    }
                    NavigationLink("Why is it quiet?", value: SettingsPage.whyQuiet)
                } footer: { Text("A narrator that knows the road and when to be quiet.") }

                Section {
                    Toggle("Avoid tolls", isOn: $avoidTolls)
                    NavigationLink(value: SettingsPage.tripCost) {
                        LabeledContent("Trip cost", value: model.tolls.payment?.label ?? "Payment not chosen")
                    }
                } header: { Text("Routes") } footer: {
                    Text("Each trip starts with this choice; you can change it on the route card. Reroutes keep the trip's choice.")
                }

                Section("Alerts") {
                    Toggle("Chime when 5+ mph over the limit", isOn: $speedChime)
                        .onChange(of: speedChime) { _, v in model.speedChimeEnabled = v }
                }

                RoadDataSection(roads: model.roads)

                TransitSettingsSection()

                Section("Favorites") {
                    if model.favorites.items.isEmpty {
                        Text("No favorites yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.favorites.items) { f in
                        FavoriteEditor(favorite: f)
                    }
                    .onDelete { idx in idx.map { model.favorites.items[$0] }.forEach(model.favorites.remove) }
                }

                Section("Debug") {
                    ShareLink(item: DebugLog.shared.url) { Label("Export debug log", systemImage: "doc.text") }
                    Button("Clear debug log", role: .destructive) { DebugLog.shared.clear() }
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                    LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-")
                    Text("Map, search and routes: Apple Maps. Speed limits and lane data © OpenStreetMap contributors (ODbL). Transit trip planning: Transitous. Stories from Wikipedia and other sources, CC BY-SA 4.0, credited on each story. Subway and commuter rail lines: MBTA data provided by MassDOT.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("The Deceased is an original voice made with Kokoro-82M (Apache License 2.0). He isn't a real person, living or otherwise.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .recorder: RecorderView(store: model.voicePack)
                case .take(let key): TakeView(rec: model.voicePack.recorder, key: key)
                case .sideCheck: SideCheckView(rec: model.voicePack.recorder)
                case .stories: StoriesSettingsView()
                case .storyTopics: StoryCategoriesView()
                case .journal: TripJournalView()
                case .myStories: MyStoriesView()
                case .tripCost: TripCostSettingsView()
                case .whyQuiet: WhyQuietView()
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct VoiceSection: View {
    let pack: VoicePackStore
    var isNavigating = false
    @State private var isChoosing = false

    var body: some View {
        Section {
            Picker("Narrator", selection: Binding(get: { pack.choice }, set: { pack.choose($0) })) {
                Text(VoicePackStore.deceasedName).tag(VoiceChoice.deceased)
                if let own = pack.imported { Text(own.name ?? "Your voice pack").tag(VoiceChoice.imported) }
                Text("iPhone voice").tag(VoiceChoice.iPhone)
            }
            if let m = pack.manifest, pack.choice == .imported {
                LabeledContent("Street names", value: m.streetCount.formatted())
                if !m.missingFixed.isEmpty {
                    LabeledContent("Missing phrases", value: m.missingFixed.count.formatted())
                }
            }
            Button("Play a sample") { pack.playSample() }
            Button { isChoosing = true } label: {
                HStack {
                    Text(pack.isImporting ? "Importing…" : "Import Voice Pack")
                    if pack.isImporting { Spacer(); ProgressView() }
                }
            }
            .disabled(pack.isImporting)
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.zip]) { result in
                if case .success(let url) = result { Task { await pack.importPack(from: url) } }
            }
            if pack.imported != nil {
                Button("Remove your voice pack", role: .destructive) { pack.remove() }.disabled(pack.isImporting)
            }
            NavigationLink("Record a voice pack", value: SettingsPage.recorder)
                .disabled(isNavigating)
            Picker("Street names", selection: Binding(get: { pack.streetNames }, set: { pack.streetNames = $0 })) {
                Text("iPhone voice").tag(StreetNameVoice.iPhoneVoice)
                Text("Leave out").tag(StreetNameVoice.leaveOut)
            }
            if let message = pack.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Voice") } footer: {
            Text(isNavigating ? "Recording is off during a trip." : "The iPhone voice says street names, or they're left out. The Deceased tells stories himself where his recordings are on this iPhone (they download on Wi-Fi); the iPhone voice tells the rest. Changes apply to the next trip.")
        }
    }
}

struct FavoriteEditor: View {
    @Environment(AppModel.self) private var model
    let favorite: Favorite
    @State private var recipient = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(favorite.name).font(.headline)
            TextField("Auto-share ETA with (phone or email)", text: $recipient)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { save() }
                .onDisappear { save() }
        }
        .onAppear { recipient = favorite.autoShareRecipient ?? "" }
    }

    private func save() {
        var f = favorite
        let t = recipient.trimmingCharacters(in: .whitespaces)
        f.autoShareRecipient = t.isEmpty ? nil : t
        if f != favorite { model.favorites.update(f) }
    }
}
