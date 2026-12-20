import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("speedChime") private var speedChime = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Voice") {
                    LabeledContent("Narrator", value: "iPhone voice")
                    Text("The custom narrator voice pack can be imported here once it's built (Phase 6).")
                        .font(.footnote).foregroundStyle(.secondary)
                }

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
