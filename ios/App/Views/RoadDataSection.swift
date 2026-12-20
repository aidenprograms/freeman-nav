import NavCore
import SwiftUI

/// Settings: the highways file, state packs and updates.
struct RoadDataSection: View {
    let roads: RoadLibrary
    @AppStorage("roadsOverCellular") private var overCellular = false

    var body: some View {
        Section {
            if let base = roads.base {
                LabeledContent("Highways, all states", value: "Built \(base.builtAt.prefix(10))")
            } else if let done = roads.progress["base"] {
                DownloadProgress(title: "Highways, all states", done: done)
            } else {
                Button("Download highways, all states") { Task { await roads.downloadBase() } }
            }
            NavigationLink {
                StatePacksView(roads: roads)
            } label: {
                LabeledContent("State packs", value: "\(roads.installed.filter { !$0.isBase }.count) installed")
            }
            if let built = roads.originalBuiltAt {
                LabeledContent("Original areas", value: "Built \(built.prefix(10))")
                    .swipeActions { Button("Remove", role: .destructive) { roads.removeOriginal() } }
            }
            if !roads.updates.isEmpty {
                Button("Update road data (\(size(roads.updates.map(\.bytes).reduce(0, +))))") { Task { await roads.updateAll() } }
                    .disabled(!roads.progress.isEmpty)
            }
            Toggle("Download over cellular", isOn: $overCellular)
            if let message = roads.message { Text(message).font(.footnote).foregroundStyle(.red) }
        } header: { Text("Speed limits & lane data") } footer: {
            Text("Outside your state packs and original areas, only highways and main roads have limits and lanes. From OpenStreetMap. Gray “~” limits are estimates from the road type. Road signs always win.")
        }
        .task { await roads.refresh() }
    }
}

private struct StatePacksView: View {
    let roads: RoadLibrary

    var body: some View {
        List {
            Section {
                if roads.statePacks.isEmpty { Text("The list couldn't be loaded.").foregroundStyle(.secondary) }
                ForEach(roads.statePacks.sorted { $0.name < $1.name }) { f in
                    if let done = roads.progress[f.id] {
                        DownloadProgress(title: f.name, done: done)
                    } else {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(f.name)
                                Text(size(f.bytes)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if roads.isInstalled(f) {
                                Button("Remove", role: .destructive) { roads.remove(f) }
                            } else {
                                Button("Download") { Task { await roads.download(f) } }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } footer: {
                Text("A pack adds every street in the state. Keep the app open while it downloads. Changes apply to the next trip.")
            }
            if let message = roads.message { Text(message).font(.footnote).foregroundStyle(.red) }
        }
        .navigationTitle("State Packs")
        .refreshable { await roads.refresh() }
    }
}

private struct DownloadProgress: View {
    let title: String
    let done: Double
    var body: some View {
        ProgressView(value: min(max(done, 0), 1)) { Text(title) } currentValueLabel: { Text(done, format: .percent.precision(.fractionLength(0))) }
    }
}

private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
