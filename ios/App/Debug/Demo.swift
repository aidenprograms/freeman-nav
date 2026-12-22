#if DEBUG
import CoreLocation
import MapKit
import NavCore
import SwiftUI

/// Sample data for the screenshot job (.github/workflows/screenshots.yml): launch with
/// `-demo <scenario>` and the app opens that screen with fixed data. Debug builds only.
enum Demo {
    enum Scenario: String, CaseIterable {
        case search, results, preview, driving, drivingEstimate = "driving-estimate", arrival, settings, recorder, take
        case tolls, walkPreview = "walk-preview", walking, ride
    }

    static var requested: Scenario? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demo"), args.indices.contains(i + 1) else { return nil }
        return Scenario(rawValue: args[i + 1])
    }
    static var isRunning: Bool { requested != nil }

    /// Boston Common, heading toward Fenway Park.
    static let start = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 42.35510, longitude: -71.06540), altitude: 10,
                                  horizontalAccuracy: 5, verticalAccuracy: 5, course: 250, speed: 0, timestamp: Date())
    static var fenway: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 42.34668, longitude: -71.09724),
                                                    addressDictionary: ["Street": "4 Jersey St", "City": "Boston", "State": "MA"]))
        item.name = "Fenway Park"
        return item
    }

    /// Logan Airport: the fastest way from downtown goes through a toll tunnel.
    static var logan: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 42.3656, longitude: -71.0096),
                                                    addressDictionary: ["Street": "1 Harborside Dr", "City": "Boston", "State": "MA"]))
        item.name = "Logan Airport"
        return item
    }

    @MainActor
    static func run(_ s: Scenario, model: AppModel) async {
        model.carLocation = start
        seedFavorites(model)
        defer { dumpRoute(model, name: s.rawValue) }
        switch s {
        case .search:
            model.searchDetent = .medium
        case .results:
            model.searchDetent = .large
            model.search.setRegion(around: start.coordinate)
            model.search.setQuery("coffee")
        case .preview:
            await model.choose(fenway)
        case .tolls:
            await model.choose(logan)
            model.avoidTolls = true
        case .walkPreview:
            model.travelMode = .walk
            await model.choose(fenway)
        case .ride:
            model.travelMode = .ride
            await model.choose(fenway)
        case .walking:
            model.travelMode = .walk
            await model.choose(fenway)
            guard model.selectedRoute != nil else { return }
            model.startNavigation()
            guard let session = model.session else { return }
            let r = session.route
            let d = max(20, (r.steps.count > 2 ? r.steps[2].maneuverDistance : r.polyline.length / 3) - 60)
            let course = r.polyline.bearing(from: d - 10, to: d)
            for back in [30.0, 20, 10, 0] {
                let fix = CLLocation(coordinate: r.polyline.coordinate(at: d - back).cl, altitude: 10, horizontalAccuracy: 5,
                                     verticalAccuracy: 5, course: course, speed: 1.4, timestamp: Date())
                model.carLocation = fix
                session.handle(location: fix)
                try? await Task.sleep(for: .milliseconds(150))
            }
        case .driving, .drivingEstimate, .arrival:
            await model.choose(fenway)
            guard model.selectedRoute != nil else { return }
            model.startNavigation()
            guard let session = model.session else { return }
            // Put the car 180 m before the second maneuver, moving along the route.
            let r = session.route
            let target = r.steps.count > 2 ? r.steps[2].maneuverDistance - 180 : r.polyline.length / 3
            let d = max(30, target)
            let p = r.polyline.coordinate(at: d)
            let course = r.polyline.bearing(from: d - 20, to: d)
            let mph = s == .drivingEstimate ? 27.0 : 31.0
            for back in [60.0, 40, 20, 0] {   // a few fixes, so the camera settles on the heading
                let q = r.polyline.coordinate(at: d - back)
                let fix = CLLocation(coordinate: q.cl, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5,
                                     course: course, speed: mph / 2.236936, timestamp: Date())
                model.carLocation = fix
                session.handle(location: fix)
                try? await Task.sleep(for: .milliseconds(150))
            }
            _ = p
            if s == .driving {
                session.demo(lanes: LaneGuidance(lanes: [
                    LaneInfo(indications: ["left"], recommended: true),
                    LaneInfo(indications: ["left", "through"], recommended: true),
                    LaneInfo(indications: ["through"], recommended: false),
                    LaneInfo(indications: ["through", "right"], recommended: false),
                ], sourceSegmentId: 0), limit: SpeedLimitResult(mph: 30, source: .posted, segmentId: 0), mph: 31)
            } else if s == .drivingEstimate {
                session.demo(lanes: nil, limit: SpeedLimitResult(mph: 25, source: .estimated, segmentId: 0), mph: 27)
            } else {
                session.demo(lanes: nil, limit: nil, mph: 0, arrived: true)
            }
        case .settings:
            model.showSettings = true
        case .recorder:
            model.showSettings = true
            model.settingsPath = [.recorder]
        case .take:
            model.showSettings = true
            model.settingsPath = [.recorder, .take("man.turn_left")]
        }
    }

    /// Saves the chosen route's raw MapKit steps so a surprising screenshot can become a NavCore
    /// test fixture. The screenshot job copies these out of the simulator.
    @MainActor
    static func dumpRoute(_ model: AppModel, name: String) {
        guard let r = model.selectedRoute else { return }
        let nav = NavRoute(r)
        let obj: [String: Any] = [
            "scenario": name,
            "expectedTravelTime": r.expectedTravelTime,
            "instructions": r.steps.map(\.instructions),
            "stepPolylines": r.steps.map { $0.polyline.coordinateList.map { [$0.latitude, $0.longitude] } },
            "parsed": nav.steps.map { "\($0.maneuver.kind.rawValue) angle=\($0.turnAngle.map { String(format: "%.0f", $0) } ?? "-")\($0.usedAngleFallback ? " FALLBACK" : "")\($0.sideDisagreement ? " SIDE-DISAGREEMENT" : "")" },
        ]
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("route-\(name).json")
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) { try? data.write(to: url) }
    }

    @MainActor
    private static func seedFavorites(_ model: AppModel) {
        guard model.favorites.items.isEmpty else { return }
        model.favorites.add(Favorite(name: "Home", latitude: 42.3736, longitude: -71.1097, address: "Cambridge"))
        model.favorites.add(Favorite(name: "Work", latitude: 42.3496, longitude: -71.0746, address: "Back Bay"))
        model.favorites.add(Favorite(name: "Gym", latitude: 42.3601, longitude: -71.0942, address: "Kendall Sq"))
        model.favorites.add(Favorite(name: "Fenway Park", latitude: 42.34668, longitude: -71.09724, address: "4 Jersey St"))
    }
}
#endif
