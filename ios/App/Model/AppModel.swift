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
    var routes: [MKRoute] = []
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
        do {
            routes = try await RouteService.routes(from: here, to: destination)
            selectedRouteIndex = 0
            if routes.isEmpty { errorMessage = "No driving route found." }
        } catch {
            errorMessage = "Couldn't get directions: \(error.localizedDescription)"
        }
    }

    func cancelPreview() {
        phase = .browsing
        destination = nil
        routes = []
        lookAroundScene = nil
    }

    // MARK: navigation

    func startNavigation() {
        guard let route = selectedRoute, let destination else { return }
        let s = NavigationSession(route: route, destination: destination, narrator: voicePack.narrator,
                                  roads: roads.source, share: share)
        s.speedChimeEnabled = speedChimeEnabled
        session = s
        phase = .navigating
        location.beginNavigation()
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
