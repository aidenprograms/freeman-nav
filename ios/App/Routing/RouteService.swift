import MapKit

/// MapKit routing: traffic-aware routes, alternates, and ETA refreshes.
enum RouteService {
    static func routes(from origin: CLLocationCoordinate2D, to destination: MKMapItem, alternates: Bool = true) async throws -> [MKRoute] {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = destination
        req.transportType = .automobile
        req.requestsAlternateRoutes = alternates
        req.departureDate = Date()
        let response = try await MKDirections(request: req).calculate()
        return response.routes
    }

    /// Fresh traffic-aware remaining travel time (seconds) from the current position.
    static func eta(from origin: CLLocationCoordinate2D, to destination: MKMapItem) async throws -> TimeInterval {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = destination
        req.transportType = .automobile
        req.departureDate = Date()
        return try await MKDirections(request: req).calculateETA().expectedTravelTime
    }
}
