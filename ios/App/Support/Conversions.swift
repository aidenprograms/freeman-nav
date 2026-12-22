import CoreLocation
import MapKit
import NavCore

extension Coordinate {
    init(_ c: CLLocationCoordinate2D) { self.init(lat: c.latitude, lon: c.longitude) }
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

extension MKPolyline {
    var coordinateList: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }
}

extension LocationFix {
    init(_ l: CLLocation, clock: Double) {
        self.init(coordinate: Coordinate(l.coordinate),
                  course: l.course >= 0 ? l.course : nil,
                  speed: l.speed >= 0 ? l.speed : nil,
                  horizontalAccuracy: l.horizontalAccuracy >= 0 ? l.horizontalAccuracy : 999,
                  timestamp: clock)
    }
}

extension NavRoute {
    /// Builds a NavCore route from a MapKit route.
    init(_ route: MKRoute) {
        let polylines = route.steps.map { $0.polyline.coordinateList.map { Coordinate($0) } }
        let texts = route.steps.map(\.instructions)
        self = NavRoute.fromMapKit(stepPolylines: polylines, instructions: texts, expectedTravelTime: route.expectedTravelTime)
    }
}

enum Format {
    /// US distance: "0.3 mi", "2.4 mi", "500 ft".
    static func distance(_ meters: Double) -> String {
        let miles = meters / Geo.metersPerMile
        if miles >= 0.1 {
            return miles >= 10 ? String(format: "%.0f mi", miles) : String(format: "%.1f mi", miles)
        }
        let feet = meters / Geo.metersPerFoot
        return "\(max(50, Int((feet / 50).rounded()) * 50)) ft"
    }

    static func duration(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return "\(max(1, m)) min" }
        return "\(m / 60) hr \(m % 60) min"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

extension ManeuverKind {
    var symbolName: String {
        switch self {
        case .turnLeft, .sharpLeft: return "arrow.turn.up.left"
        case .turnRight, .sharpRight: return "arrow.turn.up.right"
        case .slightLeft, .keepLeft, .exitLeft: return "arrow.up.left"
        case .slightRight, .keepRight, .exitRight: return "arrow.up.right"
        case .uTurn: return "arrow.uturn.left"
        case .exit: return "arrow.triangle.branch"
        case .merge: return "arrow.merge"
        case .roundabout: return "arrow.triangle.turn.up.right.circle"
        case .arrive: return "mappin.circle.fill"
        case .depart, .continueStraight, .unknown: return "arrow.up"
        }
    }
}
