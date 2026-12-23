import CoreLocation
import Foundation
import NavCore

/// Where the driving camera looks: tilted, turned to the car's heading, farther out at speed,
/// closer before a turn, with the car in the lower third of the screen. Pure math, so it's testable.
struct DrivingCamera: Equatable {
    struct Pose: Equatable {
        var center: CLLocationCoordinate2D
        /// Meters from the camera to the center of the view.
        var distance: Double
        var heading: Double
        var pitch: Double

        static func == (a: Pose, b: Pose) -> Bool {
            a.center.latitude == b.center.latitude && a.center.longitude == b.center.longitude
                && a.distance == b.distance && a.heading == b.heading && a.pitch == b.pitch
        }
    }

    static let minDistance = 380.0
    static let maxDistance = 1_500.0
    static let pitch = 55.0
    static let turnPitch = 48.0
    /// How far ahead of the car the view centers, as a share of the camera distance. At a 55 degree tilt this
    /// puts the car about a third of the way up the screen, above the trip bar.
    static let lookAhead = 0.15
    /// Heading smoothing per fix (0 = never turns, 1 = jumps).
    static let headingResponse = 0.45

    private(set) var heading: Double?
    private(set) var distance: Double = minDistance

    /// - Parameters:
    ///   - speed: meters per second.
    ///   - course: degrees, nil when unknown (standing still, poor GPS).
    ///   - toManeuver: meters to the next turn, nil when there is none.
    /// - routeHeading: the route's direction just ahead of the car, when it is on the route. Preferred
    ///   over GPS course: it is steady at any speed, including walking pace.
    mutating func pose(car: CLLocationCoordinate2D, speed: Double, course: Double?, toManeuver: Double?,
                       routeHeading: Double? = nil) -> Pose {
        // Only trust the GPS course while moving; standing still, it wanders.
        if let c = routeHeading ?? (speed > 1.5 ? course : nil) {
            if let h = heading {
                heading = Geo.normalize(h + Geo.angleDiff(from: h, to: c) * Self.headingResponse)
            } else {
                heading = Geo.normalize(c)
            }
        }
        let h = heading ?? 0

        var target = min(Self.maxDistance, max(Self.minDistance, Self.minDistance + speed * 28))
        var pitch = Self.pitch
        if let d = toManeuver, d < 400 {
            // Close enough that the turn stays on screen below the banner (seen in the 2026-12-22 screenshots).
            target = min(target, Self.minDistance + d * 1.2)
            pitch = Self.turnPitch
        }
        // Zoom eases toward the target so a speed change doesn't pump the map in and out.
        distance += (target - distance) * 0.35
        distance = min(Self.maxDistance, max(Self.minDistance * 0.85, distance))

        let ahead = Geo.destination(from: Coordinate(lat: car.latitude, lon: car.longitude), bearing: h, distance: distance * Self.lookAhead)
        return Pose(center: CLLocationCoordinate2D(latitude: ahead.lat, longitude: ahead.lon), distance: distance, heading: h, pitch: pitch)
    }
}

extension NavCore.Polyline {
    /// The route split where the car is: the part already driven and the part still ahead.
    func split(at d: Double) -> (traveled: [CLLocationCoordinate2D], ahead: [CLLocationCoordinate2D]) {
        guard points.count >= 2 else { return ([], points.map(\.cl)) }
        let cut = min(max(d, 0), length)
        let here = coordinate(at: cut).cl
        var before: [CLLocationCoordinate2D] = [], after: [CLLocationCoordinate2D] = []
        for (p, c) in zip(points, cumulative) {
            if c < cut { before.append(p.cl) } else if c > cut { after.append(p.cl) }
        }
        return (before + [here], [here] + after)
    }
}
