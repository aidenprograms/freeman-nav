import MapKit
import SwiftUI

/// The route card: where, which way, and Go.
struct RoutePreviewCard: View {
    @Environment(AppModel.self) private var model
    @State private var showAddFavorite = false
    @State private var favoriteName = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest text sizes the card can be taller than the screen: then it scrolls.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(Theme.Space.l)
        .glassCard()
        .sheet(item: Binding(get: { model.tollListCost.map(IdentifiedCost.init) }, set: { model.tollListCost = $0?.cost })) {
            TollListSheet(cost: $0.cost)
        }
        .sheet(item: Binding(get: { model.carField }, set: { model.carField = $0 })) { field in
            NavigationStack {
                CarSettingsForm(focus: field)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.carField = nil } } }
            }
        }
        .alert("Add to Favorites", isPresented: $showAddFavorite) {
            TextField("Name (e.g. Home)", text: $favoriteName)
            Button("Add") { addFavorite() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var content: some View {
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

            if let scene = model.lookAroundScene, !typeSize.isAccessibilitySize {
                LookAroundPreview(initialScene: scene)
                    .frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
                    .accessibilityLabel("Look Around preview")
            }

            ModePicker()

            if model.isLoadingRoutes {
                HStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text("Finding routes…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 64)
            } else if model.travelMode == .ride {
                RidePanel()
            } else if model.travelMode == .transit {
                TransitOptionsPanel()
            } else {
                if model.travelMode == .drive { TollRow() }
                VStack(spacing: Theme.Space.xs) {
                    ForEach(model.routes.indices, id: \.self) { i in
                        RouteRow(route: model.routes[i], fastest: model.routes.count > 1 && i == fastestIndex,
                                 selected: i == model.selectedRouteIndex, showTolls: model.travelMode == .drive,
                                 cost: cost(i), comparison: comparison(i)) {
                            model.selectedRouteIndex = i
                        }
                    }
                }
                if model.travelMode == .drive, !model.routes.isEmpty, model.tolls.data != nil { TripCostPanel() }
            }

            if model.travelMode == .transit {
                Button { model.startNavigation() } label: { Label("Start", systemImage: "tram.fill") }
                    .buttonStyle(.primary)
                    .disabled(model.transit.selected == nil)
            } else if model.travelMode != .ride {
                Button { model.startNavigation() } label: {
                    Label("Go", systemImage: model.travelMode == .walk ? "figure.walk" : "location.north.fill")
                }
                .buttonStyle(.primary)
                .disabled(model.selectedRoute == nil)
            }
        }
    }

    private func cost(_ i: Int) -> RouteCost? {
        model.travelMode == .drive && model.routeCosts.indices.contains(i) ? model.routeCosts[i] : nil
    }

    /// Each other route against the fastest one, tolls and gas together.
    private func comparison(_ i: Int) -> String? {
        guard let f = fastestIndex, f != i, let mine = cost(i), let fast = cost(f) else { return nil }
        return mine.trip.compared(to: fast.trip, seconds: model.routes[i].expectedTravelTime, otherSeconds: model.routes[f].expectedTravelTime)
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
    @Environment(\.dynamicTypeSize) private var typeSize
    let route: MKRoute
    let fastest: Bool
    let selected: Bool
    var showTolls = false
    var cost: RouteCost? = nil
    var comparison: String? = nil
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
            if let cost {
                RouteCostLine(cost: cost, comparison: comparison)
                    .padding(.horizontal, Theme.Space.m).padding(.bottom, Theme.Space.s)
            }
        }
        .background(selected ? Theme.accent.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
    }

    private var row: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    // At accessibility sizes the labels go under the time, so no word breaks mid-letter.
                    let header = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Theme.Space.s))
                    header {
                        Text(Format.duration(route.expectedTravelTime)).font(.title2.weight(.bold)).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: Theme.Space.s) {
                            if fastest {
                                Text("Fastest").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                                    .fixedSize()
                            }
                            if showTolls && route.hasTolls {
                                Label("Tolls", systemImage: "dollarsign.circle.fill")
                                    .font(.caption.weight(.bold)).foregroundStyle(.orange)
                                    .fixedSize()
                            }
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

/// Drive / Walk / Transit / Ride, each with its time.
private struct ModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(TravelMode.shown) { mode in
                let selected = model.travelMode == mode
                Button { model.travelMode = mode } label: {
                    VStack(spacing: 2) {
                        Image(systemName: mode.symbol).font(.body.weight(.semibold))
                        Text(time(mode)).font(.footnote.weight(.semibold)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: Theme.minTarget + 8)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? Theme.signGreen : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: Theme.Radius.small + 4, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.small + 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(mode.title), \(time(mode))")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func time(_ mode: TravelMode) -> String {
        if model.isLoadingRoutes || (mode == .transit && model.transit.isLoading) { return mode.title }
        guard let t = model.bestTime(for: mode) else { return mode == .ride ? "Ride" : mode == .transit ? "Transit" : "None" }
        return mode == .ride ? "~\(Format.duration(t))" : Format.duration(t)
    }
}

/// The trip's Avoid Tolls switch and how it compares with the fastest route.
private struct TollRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Toggle(isOn: $model.avoidTolls) {
                Label("Avoid tolls", systemImage: "dollarsign.circle")
            }
            .tint(Theme.signGreen)
            if let line = model.tollAdvice.message(avoiding: model.avoidTolls) {
                let warning = model.tollAdvice.isWarning(avoiding: model.avoidTolls)
                Label(line, systemImage: warning ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.footnote.weight(warning ? .semibold : .regular))
                    .foregroundStyle(warning ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.Space.xs)
    }
}

/// Opens Uber or Lyft with the destination filled in. Prices and pickup times stay in their apps.
private struct RidePanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let t = model.bestTime(for: .ride) {
                Text("About \(Format.duration(t)) by car once you're picked up.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: Theme.Space.s) {
                Button {
                    if let d = model.destination, let url = RideLinks.uber(to: d) { openURL(url) }
                } label: {
                    Label("Uber", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity, minHeight: Theme.drivingTarget - 4)
                }
                .buttonStyle(.secondary(.primary))
                .accessibilityHint("Opens Uber with this destination")
                Button {
                    if let d = model.destination, let url = RideLinks.lyft(to: d) {
                        openURL(url) { opened in if !opened { openURL(RideLinks.lyftAppStore) } }
                    }
                } label: {
                    Label("Lyft", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity, minHeight: Theme.drivingTarget - 4)
                }
                .buttonStyle(.secondary(.primary))
                .accessibilityHint("Opens Lyft with this destination")
            }
            Text("Opens the app with your destination filled in. Prices and pickup times are shown there.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
