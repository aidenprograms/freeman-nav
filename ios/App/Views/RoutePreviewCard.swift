import MapKit
import SwiftUI

/// The route card: where, which way, and Go.
struct RoutePreviewCard: View {
    @Environment(AppModel.self) private var model
    @State private var showAddFavorite = false
    @State private var favoriteName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.destination?.name ?? "Destination").font(.title2.weight(.bold)).lineLimit(2)
                    if let addr = model.destination?.placemark.title {
                        Text(addr).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                CardIconButton(symbol: isFavorite ? "star.fill" : "star", label: isFavorite ? "In Favorites" : "Add to Favorites",
                               tint: isFavorite ? .yellow : .primary) {
                    favoriteName = model.destination?.name ?? ""
                    showAddFavorite = true
                }
                .disabled(isFavorite)
                CardIconButton(symbol: "xmark", label: "Close") { model.cancelPreview() }
            }

            if let scene = model.lookAroundScene {
                LookAroundPreview(initialScene: scene)
                    .frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
                    .accessibilityLabel("Look Around preview")
            }

            if model.isLoadingRoutes {
                HStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text("Finding routes…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                VStack(spacing: Theme.Space.xs) {
                    ForEach(model.routes.indices, id: \.self) { i in
                        RouteRow(route: model.routes[i], fastest: i == fastestIndex, selected: i == model.selectedRouteIndex) {
                            model.selectedRouteIndex = i
                        }
                    }
                }
            }

            Button { model.startNavigation() } label: {
                Label("Go", systemImage: "location.north.fill")
            }
            .buttonStyle(.primary)
            .disabled(model.selectedRoute == nil)
        }
        .padding(Theme.Space.l)
        .glassCard()
        .alert("Add to Favorites", isPresented: $showAddFavorite) {
            TextField("Name (e.g. Home)", text: $favoriteName)
            Button("Add") { addFavorite() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var fastestIndex: Int? { model.routes.indices.min { model.routes[$0].expectedTravelTime < model.routes[$1].expectedTravelTime } }
    private var isFavorite: Bool { model.destination.flatMap { model.favorites.matching($0) } != nil }

    private func addFavorite() {
        guard let d = model.destination else { return }
        let c = d.placemark.coordinate
        let name = favoriteName.trimmingCharacters(in: .whitespaces)
        model.favorites.add(Favorite(name: name.isEmpty ? (d.name ?? "Favorite") : name,
                                     latitude: c.latitude, longitude: c.longitude, address: d.placemark.title))
    }
}

private struct RouteRow: View {
    let route: MKRoute
    let fastest: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text(Format.duration(route.expectedTravelTime)).font(.title2.weight(.bold)).monospacedDigit()
                        if fastest {
                            Text("Fastest").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                        }
                    }
                    Text("Arrive \(Format.clock(Date().addingTimeInterval(route.expectedTravelTime))) · \(Format.distance(route.distance))\(route.name.isEmpty ? "" : " · via \(route.name)")")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)   // at large text, wrap instead of cutting off
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s + 2)
            .background(selected ? Theme.accent.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small round button inside a card: a quiet fill, never glass on glass.
struct CardIconButton: View {
    let symbol: String
    let label: String
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: Theme.minTarget, height: Theme.minTarget)
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
