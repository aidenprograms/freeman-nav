import CoreLocation
import Observation

/// Wraps CLLocationManager. Navigation-grade accuracy and background updates only while navigating.
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var lastLocation: CLLocation?
    @ObservationIgnored var onLocation: ((CLLocation) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        authorization = manager.authorizationStatus
    }

    func requestPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    /// Switch to navigation mode: best accuracy, every fix, keep running in the background.
    func beginNavigation(walking: Bool = false) {
        manager.activityType = walking ? .fitness : .automotiveNavigation
        if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
    }

    /// Just Ride: keeps running with the screen off, at ordinary accuracy to spare the battery.
    func beginRide() {
        beginNavigation()
        manager.activityType = .otherNavigation
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Can start by itself from a Shortcuts automation, with the app closed.
    var canStartInBackground: Bool { manager.authorizationStatus == .authorizedAlways }

    func endNavigation() {
        manager.allowsBackgroundLocationUpdates = false
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 10
        manager.stopUpdatingHeading()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if authorization == .authorizedWhenInUse || authorization == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for l in locations where l.horizontalAccuracy >= 0 {
            lastLocation = l
            onLocation?(l)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DebugLog.shared.write("location error: \(error.localizedDescription)")
    }
}
