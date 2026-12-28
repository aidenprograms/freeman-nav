import MapKit
import NavCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var driving = DrivingCamera()
    /// While driving the camera follows the car until the user pans; Recenter brings it back.
    @State private var following = true
    @State private var lastFix = Date.distantPast
    @State private var screenSize = CGSize.zero

    var body: some View {
        @Bindable var model = model
        ZStack {
            map
            switch model.phase {
            case .browsing:
                EmptyView()
            case .preview:
                VStack {
                    Spacer()
                    RoutePreviewCard()
                        .padding(.horizontal, Theme.Space.m)
                        .padding(.bottom, Theme.Space.s)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            case .navigating:
                if let s = model.session {
                    NavigationOverlay(session: s, following: following) { recenter() }
                        .transition(.opacity)
                }
            case .riding:
                if let r = model.ride {
                    VStack {
                        Spacer()
                        JustRidePanel(ride: r).padding(.horizontal, Theme.Space.m).padding(.bottom, Theme.Space.s)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            case .transit:
                VStack {
                    Spacer(minLength: 120)
                    if let t = model.trainStories, let story = t.nowPlaying {
                        StoryCard(story: story, onSkip: { t.skip() }, onQuiet: { t.quiet() })
                            .padding(.horizontal, Theme.Space.m)
                    }
                    TransitTripPanel()
                        .frame(maxHeight: 520)
                        .padding(.horizontal, Theme.Space.m)
                        .padding(.bottom, Theme.Space.s)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screenSize = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.phase)
        .sheet(isPresented: Binding(get: { model.phase == .browsing }, set: { _ in })) {
            // No custom background: on iOS 26 the system sheet is Liquid Glass.
            SearchPanel()
                .presentationDetents([.height(SearchPanel.collapsedHeight), .medium, .large], selection: $model.searchDetent)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .interactiveDismissDisabled()
                .sheet(isPresented: $model.showSettings) { SettingsView() }
                .sheet(isPresented: $model.showNearby) { NearbyDeparturesView() }
                .sheet(isPresented: $model.showGas) { GasSheet() }
                .alert("He tells stories now", isPresented: Binding(get: { model.stories.shouldAsk && model.location.lastLocation != nil && model.isParked }, set: { _ in })) {
                    Button("Turn on") { model.stories.answered(on: true) }
                    Button("Not now", role: .cancel) { model.stories.answered(on: false) }
                } message: {
                    Text("Short stories about the places you pass, between directions and never over them. To find them, CorpseGPS asks Wikipedia about the general area you're in. You can change this in Settings.")
                }
                .sheet(isPresented: $model.showJournal) {
                    NavigationStack {
                        TripJournalView()
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showJournal = false } } }
                    }
                }
        }
        // Gas while previewing or driving (while browsing it opens from the search sheet).
        .sheet(isPresented: Binding(get: { model.showGas && model.phase != .browsing }, set: { if !$0 { model.showGas = false } })) {
            GasSheet().presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(get: { model.pendingShare != nil }, set: { if !$0 { model.pendingShare = nil } })) {
            if let p = model.pendingShare {
                MessageComposeView(recipients: p.recipients, body: p.body) { model.pendingShare = nil }
                    .ignoresSafeArea()
            }
        }
        .alert("CorpseGPS", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .navigating:
                driving = DrivingCamera()
                following = true
                follow(animated: false)
            case .browsing:
                withAnimation(reduceMotion ? nil : .smooth) { camera = .userLocation(fallback: .automatic) }
            case .riding:
                withAnimation(reduceMotion ? nil : .smooth) { camera = .userLocation(followsHeading: false, fallback: .automatic) }
            case .preview:
                if model.travelMode == .transit { frameTransit() }
            case .transit:
                frameTransit()
            }
        }
        .onChange(of: model.carLocation) { _, _ in follow(animated: true) }
        .onChange(of: model.routes.count) { _, _ in frameRoutes() }
        .onChange(of: model.selectedRouteIndex) { _, _ in frameRoutes() }
        .onChange(of: model.transit.selectedID) { _, _ in frameTransit() }
        .onChange(of: model.transit.itineraries.count) { _, _ in frameTransit() }
        .onChange(of: model.travelMode) { _, m in if m == .transit { frameTransit() } else { frameRoutes() } }
    }

    // MARK: map

    private var isDriving: Bool { model.phase == .navigating }

    private var map: some View {
        Map(position: $camera) {
            if isDriving, let s = model.session {
                drivingContent(s)
            } else {
                UserAnnotation()
                if model.phase == .preview && model.travelMode != .transit { previewContent }
                if let it = shownItinerary { transitContent(it) }
            }
            if let d = model.destination {
                Marker(d.name ?? "Destination", systemImage: "flag.checkered", coordinate: d.placemark.coordinate)
                    .tint(Theme.signGreen)
            }
        }
        // Driving: muted colors and no points of interest, so the route and the next turn stand out.
        .mapStyle(isDriving
                  ? .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: true)
                  : .standard(elevation: .realistic, showsTraffic: true))
        .mapControls {
            if !isDriving {
                MapUserLocationButton()
                MapCompass()
                MapPitchToggle()
                MapScaleView()
            }
        }
        .onMapCameraChange(frequency: .onEnd) { _ in
            #if DEBUG
            Demo.cameraSettledAt = Date()
            #endif
            if isDriving && camera.positionedByUser && following {
                withAnimation(reduceMotion ? nil : .snappy) { following = false }
            }
        }
        .ignoresSafeArea()
    }

    @MapContentBuilder
    private func drivingContent(_ s: NavigationSession) -> some MapContent {
        let parts = s.route.polyline.split(at: s.state.distanceAlong)
        // Casing under the line, then the line: a clean outline with round ends and joins.
        MapPolyline(coordinates: parts.traveled)
            .stroke(Theme.traveled.opacity(0.7), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
        MapPolyline(coordinates: parts.ahead)
            .stroke(Theme.routeCasing, style: StrokeStyle(lineWidth: 13, lineCap: .round, lineJoin: .round))
        MapPolyline(coordinates: parts.ahead)
            .stroke(Theme.route, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        if let step = s.upcomingStep, step.maneuver.kind != .arrive {
            Annotation("Next turn", coordinate: s.route.polyline.coordinate(at: step.maneuverDistance).cl, anchor: .center) {
                TurnMarker(kind: step.maneuver.kind)
            }
            .annotationTitles(.hidden)
        }
        if let car = carCoordinate(s) {
            Annotation("You", coordinate: car, anchor: .center) {
                CarPuck(rotation: carRotation)
            }
            .annotationTitles(.hidden)
        }
    }

    /// The transit option on the map: the chosen one in preview, the followed one during a trip.
    private var shownItinerary: TransitItinerary? {
        switch model.phase {
        case .transit: return model.followedItinerary
        case .preview: return model.travelMode == .transit ? model.transit.selected : nil
        default: return nil
        }
    }

    @MapContentBuilder
    private func transitContent(_ it: TransitItinerary) -> some MapContent {
        ForEach(it.legs.indices, id: \.self) { i in
            let leg = it.legs[i]
            let coords = leg.path.map(\.cl)
            if leg.isTransit && leg.trip?.feedTag.hasPrefix("rg-") == true {
                // Regional schedules have no route shapes: a dashed straight line between the stops.
                MapPolyline(coordinates: coords)
                    .stroke(leg.tint, style: StrokeStyle(lineWidth: 5, lineCap: .round, dash: [10, 8]))
            } else if leg.isTransit {
                MapPolyline(coordinates: coords)
                    .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: coords)
                    .stroke(leg.tint, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            } else {
                MapPolyline(coordinates: coords)
                    .stroke(Theme.traveled, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round, dash: [2, 8]))
            }
        }
        ForEach(it.transitLegs.indices, id: \.self) { i in
            let leg = it.transitLegs[i]
            Annotation(leg.from.name, coordinate: leg.from.coordinate.cl, anchor: .center) {
                Image(systemName: leg.symbol)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(leg.textTint)
                    .frame(width: 26, height: 26)
                    .background(leg.tint, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .accessibilityLabel("Board \(leg.route.displayName) at \(leg.from.name)")
            }
            .annotationTitles(.hidden)
        }
    }

    private func frameTransit() {
        guard model.phase == .transit || (model.phase == .preview && model.travelMode == .transit), let it = shownItinerary else { return }
        let points = it.legs.flatMap(\.path).map { MKMapPoint($0.cl) }
        guard let first = points.first, screenSize.width > 0, screenSize.height > 0 else { return }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points { minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y) }
        // The map shows the whole screen; the card covers everything below `cardTop` (a share of the height).
        // Build a rect with the screen's proportions so MapKit doesn't re-center it, sized so the trip fits
        // the strip between the status bar (8%) and the card.
        let cardTop = model.phase == .transit ? 0.34 : 0.26
        let strip = cardTop - 0.08
        let aspect = Double(screenSize.width / screenSize.height)
        let w = max(maxX - minX, 800) * 1.25, h = max(maxY - minY, 800) * 1.25
        let height = max(h / strip, w / aspect)
        let width = height * aspect
        let stripMid = 0.08 + strip / 2
        let rect = MKMapRect(x: (minX + maxX) / 2 - width / 2, y: (minY + maxY) / 2 - height * stripMid, width: width, height: height)
        withAnimation(reduceMotion ? nil : .smooth) { camera = .rect(rect) }
    }

    @MapContentBuilder
    private var previewContent: some MapContent {
        ForEach(model.routes.indices, id: \.self) { i in
            if i != model.selectedRouteIndex {
                MapPolyline(model.routes[i].polyline)
                    .stroke(Theme.alternate, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            }
        }
        if let r = model.selectedRoute {
            MapPolyline(r.polyline).stroke(Theme.routeCasing, style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
            MapPolyline(r.polyline).stroke(Theme.route, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
        }
        // Every route gets a time label on the map; tapping one picks it.
        let spots = labelSpots()
        ForEach(model.routes.indices, id: \.self) { i in
            if let spot = spots[i] {
                Annotation(Format.duration(model.routes[i].expectedTravelTime), coordinate: spot, anchor: .bottom) {
                    RouteTimeLabel(time: model.routes[i].expectedTravelTime, selected: i == model.selectedRouteIndex) {
                        model.selectedRouteIndex = i
                    }
                }
                .annotationTitles(.hidden)
            }
        }
    }

    /// Label spots by route index. An alternate whose label would land too close to one
    /// already placed gets none (it's still tappable as a line and listed on the card).
    private func labelSpots() -> [Int: CLLocationCoordinate2D] {
        var placed: [Int: CLLocationCoordinate2D] = [:]
        // "Too close" grows with the trip, since longer trips are shown zoomed out.
        let minGap = max(300, (model.selectedRoute?.distance ?? 0) * 0.2)
        let order = [model.selectedRouteIndex] + model.routes.indices.filter { $0 != model.selectedRouteIndex }
        for i in order where model.routes.indices.contains(i) {
            guard let spot = labelSpot(for: i) else { continue }
            let p = MKMapPoint(spot)
            if i != model.selectedRouteIndex, placed.values.contains(where: { MKMapPoint($0).distance(to: p) < minGap }) { continue }
            placed[i] = spot
        }
        return placed
    }

    /// The chosen route's label sits 40% along it; each other route's label sits where that route is
    /// farthest from the chosen one, so labels don't land on top of each other.
    private func labelSpot(for i: Int) -> CLLocationCoordinate2D? {
        let coords = model.routes[i].polyline.coordinateList
        guard !coords.isEmpty else { return nil }
        guard i != model.selectedRouteIndex, let chosen = model.selectedRoute?.polyline.coordinateList, !chosen.isEmpty else {
            return coords[coords.count * 2 / 5]
        }
        let stride = max(1, chosen.count / 200)
        let reference = Swift.stride(from: 0, to: chosen.count, by: stride).map { MKMapPoint(chosen[$0]) }
        let candidates = coords.indices.dropFirst(coords.count / 10).dropLast(coords.count / 10)
        let best = candidates.max { a, b in
            let pa = MKMapPoint(coords[a]), pb = MKMapPoint(coords[b])
            return reference.map { $0.distance(to: pa) }.min()! < reference.map { $0.distance(to: pb) }.min()!
        }
        return coords[best ?? coords.count / 2]
    }

    /// Snapped to the route while on it, so the arrow rides the line instead of jittering beside it.
    private func carCoordinate(_ s: NavigationSession) -> CLLocationCoordinate2D? {
        if let p = s.state.snapped, !s.state.isOffRoute { return p.cl }
        return model.carLocation?.coordinate
    }

    /// The arrow turns with the car; the map turns with the camera, so the difference is what shows.
    private var carRotation: Double {
        guard let c = model.carLocation?.course, c >= 0 else { return 0 }
        return following ? Geo.angleDiff(from: driving.heading ?? c, to: c) : c - (camera.camera?.heading ?? 0)
    }

    // MARK: camera

    private func follow(animated: Bool) {
        guard isDriving, following, let s = model.session, let car = carCoordinate(s) else { return }
        let l = model.carLocation
        let st = s.state, line = s.route.polyline
        let onRoute = !st.isOffRoute && st.distanceFromRoute < 30 && st.distanceAlong + 3 < line.length
        let routeHeading = onRoute ? line.bearing(from: st.distanceAlong, to: min(line.length, st.distanceAlong + 30)) : nil
        let pose = driving.pose(car: car, speed: max(0, l?.speed ?? 0), course: (l?.course ?? -1) >= 0 ? l?.course : nil,
                                toManeuver: s.upcomingStep == nil ? nil : st.distanceToManeuver, routeHeading: routeHeading)
        let next = MapCameraPosition.camera(MapCamera(centerCoordinate: pose.center, distance: pose.distance, heading: pose.heading, pitch: pose.pitch))
        // Glide across the gap until the next fix, so the map moves continuously instead of jumping each second.
        let gap = min(1.2, max(0.2, Date().timeIntervalSince(lastFix)))
        lastFix = Date()
        if animated && !reduceMotion {
            withAnimation(.linear(duration: gap)) { camera = next }
        } else {
            camera = next
        }
    }

    private func recenter() {
        withAnimation(reduceMotion ? nil : .snappy) { following = true }
        follow(animated: !reduceMotion)
    }

    private func frameRoutes() {
        guard model.phase == .preview, !model.routes.isEmpty else { return }
        let rect = model.routes.map(\.polyline.boundingMapRect).reduce(MKMapRect.null) { $0.union($1) }
        // Room for the route card below and the labels around the line.
        let padded = rect.insetBy(dx: -rect.size.width * 0.2, dy: -rect.size.height * 0.25)
        let shifted = MKMapRect(x: padded.origin.x, y: padded.origin.y + padded.size.height * 0.35, width: padded.size.width, height: padded.size.height * 1.7)
        withAnimation(reduceMotion ? nil : .smooth) { camera = .rect(shifted) }
    }
}

// MARK: map pieces

/// The car: a white-edged arrow in the route color, Apple Maps style but in our own blue.
struct CarPuck: View {
    var rotation: Double
    @ScaledMetric private var size: CGFloat = 30

    var body: some View {
        ZStack {
            Circle().fill(.white).frame(width: size + 10, height: size + 10)
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            Image(systemName: "location.north.fill")
                .font(.system(size: size * 0.62, weight: .bold))
                .foregroundStyle(Theme.route)
                .rotationEffect(.degrees(rotation))
        }
        .accessibilityLabel("Your position")
    }
}

/// The next maneuver, marked on the line itself.
struct TurnMarker: View {
    let kind: ManeuverKind
    var body: some View {
        Image(systemName: kind.symbolName)
            .font(.system(size: 15, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(Theme.signGreen, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .accessibilityLabel("Next turn")
    }
}

/// "14 min" on each route in the preview. The chosen one is filled.
struct RouteTimeLabel: View {
    let time: TimeInterval
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(Format.duration(time))
                .font(.subheadline.weight(.bold)).monospacedDigit()
                .foregroundStyle(selected ? .white : .primary)
                .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s)
                .frame(minHeight: Theme.minTarget)
                .background(selected ? AnyShapeStyle(Theme.route) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(selected ? 0.9 : 0.5), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Route, \(Format.duration(time))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
