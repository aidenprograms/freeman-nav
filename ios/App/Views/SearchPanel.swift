import MapKit
import SwiftUI

/// The search sheet: a search field, favorites, and results. Lives in a system sheet, so on iOS 26
/// it sits on Liquid Glass; nothing in here is glass itself.
struct SearchPanel: View {
    static let collapsedHeight: CGFloat = 164

    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        let search = model.search
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Where to?", text: Binding(get: { search.query }, set: { search.setQuery($0) }))
                        .font(.body.weight(.medium))
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { Task { await submitSearch() } }
                    if !search.query.isEmpty {
                        Button { search.setQuery("") } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, Theme.Space.l)
                .frame(minHeight: 48)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

                Button { model.showNearby = true } label: {
                    Image(systemName: "tram.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel("Nearby transit departures")

                Button { model.showGas = true } label: {
                    Image(systemName: "fuelpump.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel("Gas stations nearby")

                Button { model.showSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel("Settings")
            }
            .padding(.top, Theme.Space.xl)

            // Hidden while typing, so results have the room.
            if search.query.isEmpty && !focused {
                Button { model.startJustRide() } label: { Label(model.ride == nil ? "Just Ride" : "Back to Just Ride", systemImage: "text.book.closed.fill") }
                    .buttonStyle(.primary)
                    .accessibilityHint("No destination. He tells stories about what's nearby.")
            }

            if search.query.isEmpty {
                FavoritesRow()
            } else {
                List(search.completions, id: \.self) { c in
                    Button {
                        Task {
                            focused = false
                            if let item = try? await model.search.resolve(c) { await model.choose(item) }
                        }
                    } label: {
                        HStack(spacing: Theme.Space.m) {
                            Image(systemName: "mappin")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.red.gradient, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                if !c.subtitle.isEmpty {
                                    Text(c.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .overlay {
                    if search.completions.isEmpty {
                        ContentUnavailableView.search(text: search.query)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.l + 4)
        .onChange(of: focused) { _, f in if f { model.searchDetent = .large } }
        .onAppear {
            if let c = model.carLocation?.coordinate ?? model.location.lastLocation?.coordinate { model.search.setRegion(around: c) }
        }
    }

    private func submitSearch() async {
        let near = model.carLocation?.coordinate ?? model.location.lastLocation?.coordinate
        let items = (try? await model.search.search(model.search.query, near: near)) ?? []
        if let first = items.first { await model.choose(first) }
    }
}

struct FavoritesRow: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric private var tile: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Favorites").font(.title3.weight(.bold))
            if model.favorites.items.isEmpty {
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "star").font(.title3).foregroundStyle(Theme.accent)
                        .frame(width: tile, height: tile)
                        .background(Theme.accent.opacity(0.14), in: Circle())
                    Text("Tap the star on a place's route card to keep it here.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Theme.Space.l) {
                        ForEach(model.favorites.items) { f in
                            Button { Task { await model.choose(f.mapItem) } } label: {
                                VStack(spacing: Theme.Space.s) {
                                    Image(systemName: icon(for: f.name))
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: tile, height: tile)
                                        .background(color(for: f.name).gradient, in: Circle())
                                    Text(f.name).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                                        .lineLimit(1).frame(maxWidth: tile + 16)
                                    if let a = f.address {
                                        Text(a).font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: tile + 16)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Directions to \(f.name)")
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    private func icon(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("home") { return "house.fill" }
        if n.contains("work") || n.contains("office") { return "briefcase.fill" }
        if n.contains("school") || n.contains("class") { return "graduationcap.fill" }
        if n.contains("gym") { return "figure.run" }
        return "star.fill"
    }

    private func color(for name: String) -> Color {
        let n = name.lowercased()
        if n.contains("home") { return Theme.route }
        if n.contains("work") || n.contains("office") { return .brown }
        if n.contains("school") || n.contains("class") { return .orange }
        return Theme.signGreen
    }
}
