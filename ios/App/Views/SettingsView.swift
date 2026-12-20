import NavCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("speedChime") private var speedChime = false

    var body: some View {
        NavigationStack {
            Form {
                VoiceSection(pack: model.voicePack)

                Section("Alerts") {
                    Toggle("Chime when 5+ mph over the limit", isOn: $speedChime)
                        .onChange(of: speedChime) { _, v in model.speedChimeEnabled = v }
                }

                Section {
                    roadStatus
                    Button("Download again (Wi-Fi)") { Task { await model.roads.download() } }
                    Button("Download again (cellular OK)") { Task { await model.roads.download(allowCellular: true) } }
                } header: { Text("Speed limits & lane data") } footer: {
                    Text("From OpenStreetMap. Gray “~” limits are estimates from the road type. Road signs always win.")
                }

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
                    Text("Map, search and routes: Apple Maps. Speed limits and lane data © OpenStreetMap contributors (ODbL).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private var roadStatus: some View {
        switch model.roads.status {
        case .missing: LabeledContent("Status", value: "Not downloaded")
        case .downloading: HStack { Text("Downloading…"); Spacer(); ProgressView() }
        case .ready(let built): LabeledContent("Status", value: "Ready · built \(built.prefix(10))")
        case .failed(let msg): Text(msg).foregroundStyle(.red).font(.footnote)
        }
    }
}

private struct VoiceSection: View {
    let pack: VoicePackStore
    @State private var isChoosing = false

    var body: some View {
        Section {
            LabeledContent("Narrator", value: pack.manifest.map { $0.name ?? "Voice pack" } ?? "iPhone voice")
            if let m = pack.manifest {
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
            if pack.manifest != nil {
                Button("Remove voice pack", role: .destructive) { pack.remove() }.disabled(pack.isImporting)
            }
            if let message = pack.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Voice") } footer: {
            Text("Sentences with a missing phrase use the iPhone voice. Changes apply to the next trip.")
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
