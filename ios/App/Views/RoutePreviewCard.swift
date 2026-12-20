import MapKit
import SwiftUI

struct RoutePreviewCard: View {
    @Environment(AppModel.self) private var model
    @State private var showAddFavorite = false
    @State private var favoriteName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.destination?.name ?? "Destination").font(.title2.bold()).lineLimit(2)
                    if let addr = model.destination?.placemark.title {
                        Text(addr).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Button { favoriteName = model.destination?.name ?? ""; showAddFavorite = true } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star").font(.title3)
                }
                .disabled(isFavorite)
                Button { model.cancelPreview() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }
            }

            if let scene = model.lookAroundScene {
                LookAroundPreview(initialScene: scene)
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }

            if model.isLoadingRoutes {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                ForEach(model.routes.indices, id: \.self) { i in
                    let r = model.routes[i]
                    Button { model.selectedRouteIndex = i } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Format.duration(r.expectedTravelTime)).font(.title3.bold())
                                Text("\(Format.distance(r.distance)) · \(r.name)")
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if i == model.selectedRouteIndex {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(i == model.selectedRouteIndex ? Color.blue.opacity(0.12) : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }

            Button { model.startNavigation() } label: {
                Text("Go").font(.title3.bold()).frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(model.selectedRoute == nil)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .alert("Add to Favorites", isPresented: $showAddFavorite) {
            TextField("Name (e.g. Home)", text: $favoriteName)
            Button("Add") { addFavorite() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var isFavorite: Bool { model.destination.flatMap { model.favorites.matching($0) } != nil }

    private func addFavorite() {
        guard let d = model.destination else { return }
        let c = d.placemark.coordinate
        let name = favoriteName.trimmingCharacters(in: .whitespaces)
        model.favorites.add(Favorite(name: name.isEmpty ? (d.name ?? "Favorite") : name,
                                     latitude: c.latitude, longitude: c.longitude, address: d.placemark.title))
    }
}
