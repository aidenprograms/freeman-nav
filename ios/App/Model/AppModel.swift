import MapKit
import NavCore
import UIKit
import Observation
import SwiftUI

/// App-wide state: search, route preview, the active navigation, settings.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case browsing, preview, navigating }

    let location = LocationService()
    let search = SearchService()
    let favorites = FavoritesStore()
    let roads = RoadLibrary()
    let share = ShareETAService()
    let voicePack = VoicePackStore()

    var phase: Phase = .browsing
    var destination: MKMapItem?
    /// The routes on the card and map for the current mode and toll choice.
    var routes: [MKRoute] = []
    /// Drive, Walk or Ride (Transit comes in release 3). Changing it re-picks the routes.
    var travelMode: TravelMode = .drive { didSet { if travelMode != oldValue { showRoutes() } } }
    /// This trip's Avoid Tolls switch; starts from the setting.
    var avoidTolls = false { didSet { if avoidTolls != oldValue { showRoutes() } } }
    var avoidTollsByDefault: Bool {
        get { UserDefaults.standard.bool(forKey: "avoidTolls") }
        set { UserDefaults.standard.set(newValue, forKey: "avoidTolls") }
    }
    private(set) var tollAdvice: TollAdvice = .unknown
    /// nil = that request failed.
    private var fastestRoutes: [MKRoute]?
    private var avoidingRoutes: [MKRoute]?
    private var walkingRoutes: [MKRoute]?
    var selectedRouteIndex = 0
    var lookAroundScene: MKLookAroundScene?
    var session: NavigationSession?
    var errorMessage: String?
    var isLoadingRoutes = false
    /// The car on the map: the latest fix (or the demo's).
    var carLocation: CLLocation?
    /// Search sheet height.
    var searchDetent: PresentationDetent = .height(SearchPanel.collapsedHeight)
    var showSettings = false
    /// Screens pushed inside Settings (the demo opens the recorder this way).
    var settingsPath: [SettingsPage] = []

    /// Pre-filled text to present after a trip link is created.
    var pendingShare: (recipients: [String], body: String)?

    var speedChimeEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "speedChime") }
        set { UserDefaults.standard.set(newValue, forKey: "speedChime"); session?.speedChimeEnabled = newValue }
    }

    var selectedRoute: MKRoute? { routes.indices.contains(selectedRouteIndex) ? routes[selectedRouteIndex] : nil }

    func onLaunch() async {
        location.onLocation = { [weak self] l in
            Task { @MainActor in
                LocationServiceProxy.lastCoordinate = l.coordinate
                #if DEBUG
                if Demo.isRunning { return }
                #endif
                self?.carLocation = l
                self?.session?.handle(location: l)
            }
        }
        location.requestPermission()
        #if DEBUG
        if let scenario = Demo.requested {
            roads.load()
            await Demo.run(scenario, model: self)
            return
        }
        #endif
        roads.load()
        if roads.base == nil { await roads.downloadBase() }
    }

    // MARK: search -> preview

    func choose(_ item: MKMapItem) async {
        destination = item
        phase = .preview
        routes = []
        fastestRoutes = nil; avoidingRoutes = nil; walkingRoutes = nil
        tollAdvice = .unknown
        avoidTolls = avoidTollsByDefault
        lookAroundScene = nil
        await loadRoutes()
        lookAroundScene = try? await MKLookAroundSceneRequest(mapItem: item).scene
    }

    func loadRoutes() async {
        guard let destination else { return }
        guard let here = (carLocation ?? location.lastLocation)?.coordinate else {
            errorMessage = "Waiting for your location."
            return
        }
        isLoadingRoutes = true
        defer { isLoadingRoutes = false }
        // Fastest, toll-free and walking, all at once.
        async let any = Self.attempt { try await RouteService.routes(from: here, to: destination) }
        async let avoid = Self.attempt { try await RouteService.routes(from: here, to: destination, avoidTolls: true) }
        async let walk = Self.attempt { try await RouteService.routes(from: here, to: destination, type: .walking) }
        let (f, a, w) = await (any, avoid, walk)
        fastestRoutes = f.routes; avoidingRoutes = a.routes; walkingRoutes = w.routes
        tollAdvice = TollAdvice.compare(fastest: f.routes?.map(\.summary), avoiding: a.routes?.map(\.summary))
        showRoutes()
        if routes.isEmpty, travelMode != .ride || f.routes == nil {
            let failure = (travelMode == .walk ? w.error : f.error)
            errorMessage = failure.map { "Couldn't get directions: \($0.localizedDescription)" }
                ?? (travelMode == .walk ? "No walking route found." : "No driving route found.")
        }
    }

    private static func attempt(_ work: () async throws -> [MKRoute]) async -> (routes: [MKRoute]?, error: Error?) {
        do { return (try await work(), nil) } catch { return (nil, error) }
    }

    /// Picks what the card shows from the routes already fetched. No network.
    func showRoutes() {
        switch travelMode {
        case .walk:
            routes = walkingRoutes ?? []
        case .drive, .ride, .transit:
            let f = fastestRoutes ?? [], a = avoidingRoutes ?? []
            if avoidTolls && avoidingRoutes == nil {
                routes = f   // the toll-free request failed; the rows still say which routes have tolls
            } else {
                routes = TollAdvice.routesToShow(avoidTolls: avoidTolls, fastest: f.map(\.summary), avoiding: a.map(\.summary))
                    .map { $0.fromAvoiding ? a[$0.index] : f[$0.index] }
            }
        }
        selectedRouteIndex = 0
    }

    /// Quickest time for a mode, for the mode picker. nil while loading or if there is no route.
    func bestTime(for mode: TravelMode) -> TimeInterval? {
        let list: [MKRoute]?
        switch mode {
        case .walk: list = walkingRoutes
        case .drive, .ride: list = avoidTolls ? routes(forDrive: true) : fastestRoutes
        case .transit: list = nil
        }
        return list?.map(\.expectedTravelTime).min()
    }

    private func routes(forDrive: Bool) -> [MKRoute]? {
        guard let f = fastestRoutes else { return nil }
        let a = avoidingRoutes ?? []
        return TollAdvice.routesToShow(avoidTolls: true, fastest: f.map(\.summary), avoiding: a.map(\.summary))
            .map { $0.fromAvoiding ? a[$0.index] : f[$0.index] }
    }

    func cancelPreview() {
        phase = .browsing
        destination = nil
        routes = []
        lookAroundScene = nil
    }

    // MARK: navigation

    func startNavigation() {
        guard travelMode == .drive || travelMode == .walk, let route = selectedRoute, let destination else { return }
        let walking = travelMode == .walk
        let s = NavigationSession(route: route, destination: destination, narrator: voicePack.narrator,
                                  roads: walking ? nil : roads.source, share: share,
                                  walking: walking, avoidTolls: !walking && avoidTolls)
        s.speedChimeEnabled = speedChimeEnabled
        session = s
        phase = .navigating
        location.beginNavigation(walking: walking)
        UIApplication.shared.isIdleTimerDisabled = true
        s.start()
        if let fav = favorites.matching(destination), let to = fav.autoShareRecipient, !to.isEmpty {
            Task { await shareETA(recipients: [to]) }
        }
    }

    func endNavigation() {
        session?.stop(lastLocation: location.lastLocation)
        session = nil
        location.endNavigation()
        UIApplication.shared.isIdleTimerDisabled = false
        cancelPreview()
    }

    func shareETA(recipients: [String] = []) async {
        guard let s = session else { return }
        do {
            let url = try await share.start(destinationName: s.destination.name)
            let body = "Heading to \(s.destinationName), ETA \(Format.clock(s.arrivalDate)). Live: \(url.absoluteString)"
            if MessageComposeView.canSend {
                pendingShare = (recipients, body)
            } else {
                UIPasteboard.general.string = body
                errorMessage = "Texting isn't available, so the link was copied."
            }
        } catch {
            errorMessage = "Couldn't start sharing: \(error.localizedDescription)"
        }
    }
}

extension MKRoute {
    var summary: RouteSummary { RouteSummary(seconds: expectedTravelTime, hasTolls: hasTolls) }
}
