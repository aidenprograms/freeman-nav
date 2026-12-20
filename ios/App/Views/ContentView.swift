import MapKit
import NavCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        ZStack {
            map
            switch model.phase {
            case .browsing:
                EmptyView()
            case .preview:
                VStack { Spacer(); RoutePreviewCard().padding(.horizontal, 12).padding(.bottom, 8) }
            case .navigating:
                if let s = model.session { NavigationOverlay(session: s) }
            }
        }
        .sheet(isPresented: Binding(get: { model.phase == .browsing }, set: { _ in })) {
            SearchPanel()
                .presentationDetents([.height(96), .medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationBackground(.regularMaterial)
                .presentationCornerRadius(24)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: Binding(get: { model.pendingShare != nil }, set: { if !$0 { model.pendingShare = nil } })) {
            if let p = model.pendingShare {
                MessageComposeView(recipients: p.recipients, body: p.body) { model.pendingShare = nil }
                    .ignoresSafeArea()
            }
        }
        .alert("Freeman Nav", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .onChange(of: model.phase) { _, phase in
            withAnimation {
                switch phase {
                case .navigating: camera = .userLocation(followsHeading: true, fallback: .automatic)
                case .browsing: camera = .userLocation(fallback: .automatic)
                case .preview: break
                }
            }
        }
        .onChange(of: model.routes.count) { _, _ in frameRoutes() }
        .onChange(of: model.selectedRouteIndex) { _, _ in frameRoutes() }
    }

    private var map: some View {
        Map(position: $camera) {
            UserAnnotation()
            if model.phase == .preview {
                ForEach(model.routes.indices, id: \.self) { i in
                    if i != model.selectedRouteIndex {
                        MapPolyline(model.routes[i].polyline).stroke(Color.gray.opacity(0.65), lineWidth: 6)
                    }
                }
                if let r = model.selectedRoute {
                    MapPolyline(r.polyline).stroke(Color.blue, lineWidth: 8)
                }
            }
            if let s = model.session {
                MapPolyline(s.mkRoute.polyline).stroke(Color.blue, lineWidth: 9)
            }
            if let d = model.destination {
                Marker(d.name ?? "Destination", coordinate: d.placemark.coordinate)
            }
        }
        .mapStyle(.standard(elevation: .realistic, showsTraffic: true))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .ignoresSafeArea()
    }

    private func frameRoutes() {
        guard model.phase == .preview, let r = model.selectedRoute else { return }
        let rect = r.polyline.boundingMapRect
        let padded = rect.insetBy(dx: -rect.size.width * 0.25, dy: -rect.size.height * 0.6)
        withAnimation { camera = .rect(padded) }
    }
}

// MARK: - Search

struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @State private var showSettings = false
    @FocusState private var focused: Bool

    var body: some View {
        let search = model.search
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Maps", text: Binding(get: { search.query }, set: { search.setQuery($0) }))
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { Task { await submitSearch() } }
                    if !search.query.isEmpty {
                        Button { search.setQuery("") } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    }
                }
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill").font(.title3).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 16)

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
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title).foregroundStyle(.primary)
                            if !c.subtitle.isEmpty { Text(c.subtitle).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .onAppear {
            if let c = model.location.lastLocation?.coordinate { model.search.setRegion(around: c) }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private func submitSearch() async {
        let items = (try? await model.search.search(model.search.query, near: model.location.lastLocation?.coordinate)) ?? []
        if let first = items.first { await model.choose(first) }
    }
}

struct FavoritesRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Favorites").font(.headline)
            if model.favorites.items.isEmpty {
                Text("Star a place from its route card to add it here.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(model.favorites.items) { f in
                            Button { Task { await model.choose(f.mapItem) } } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: icon(for: f.name))
                                        .font(.title2)
                                        .frame(width: 56, height: 56)
                                        .background(Circle().fill(Color.blue.opacity(0.15)))
                                    Text(f.name).font(.caption).lineLimit(1).frame(maxWidth: 70)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func icon(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("home") { return "house.fill" }
        if n.contains("work") || n.contains("office") { return "briefcase.fill" }
        if n.contains("school") || n.contains("class") { return "graduationcap.fill" }
        return "star.fill"
    }
}
