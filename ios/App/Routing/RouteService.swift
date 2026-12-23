import MapKit

/// How the trip is made. Transit stays hidden until release 3.
enum TravelMode: String, CaseIterable, Identifiable {
    case drive, walk, transit, ride
    var id: String { rawValue }
    static let shown: [TravelMode] = [.drive, .walk, .transit, .ride]

    var title: String {
        switch self {
        case .drive: return "Drive"
        case .walk: return "Walk"
        case .transit: return "Transit"
        case .ride: return "Ride"
        }
    }
    var symbol: String {
        switch self {
        case .drive: return "car.fill"
        case .walk: return "figure.walk"
        case .transit: return "tram.fill"
        case .ride: return "car.rear.waves.up.fill"
        }
    }
}

/// MapKit routing: traffic-aware routes, alternates, tolls, walking, and ETA refreshes.
enum RouteService {
    static func routes(from origin: CLLocationCoordinate2D, to destination: MKMapItem,
                       type: MKDirectionsTransportType = .automobile, avoidTolls: Bool = false,
                       alternates: Bool = true) async throws -> [MKRoute] {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = destination
        req.transportType = type
        req.requestsAlternateRoutes = alternates
        req.departureDate = Date()
        if type == .automobile { req.tollPreference = avoidTolls ? .avoid : .any }
        let response = try await MKDirections(request: req).calculate()
        return response.routes
    }

    /// Fresh remaining travel time (seconds) from the current position.
    static func eta(from origin: CLLocationCoordinate2D, to destination: MKMapItem,
                    type: MKDirectionsTransportType = .automobile) async throws -> TimeInterval {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = destination
        req.transportType = type
        req.departureDate = Date()
        return try await MKDirections(request: req).calculateETA().expectedTravelTime
    }
}

/// Opens Uber or Lyft with the destination filled in, using only their published deep links.
/// No prices, no pickup times, no unofficial APIs. Pickup is left to the app (current location).
enum RideLinks {
    /// Uber universal link (developer.uber.com/docs/deep-linking): opens the app, or Uber's site.
    static func uber(to item: MKMapItem) -> URL? {
        var c = URLComponents(string: "https://m.uber.com/ul/")
        let p = item.placemark.coordinate
        c?.queryItems = [
            URLQueryItem(name: "action", value: "setPickup"),
            URLQueryItem(name: "pickup", value: "my_location"),
            URLQueryItem(name: "dropoff[latitude]", value: String(p.latitude)),
            URLQueryItem(name: "dropoff[longitude]", value: String(p.longitude)),
            URLQueryItem(name: "dropoff[nickname]", value: item.name ?? "Destination"),
            URLQueryItem(name: "dropoff[formatted_address]", value: item.placemark.title ?? ""),
        ]
        return c?.url
    }

    /// Lyft app link, as built by Lyft's own iOS SDK (LyftDeepLink.requestRide).
    static func lyft(to item: MKMapItem) -> URL? {
        var c = URLComponents(string: "lyft://ridetype")
        let p = item.placemark.coordinate
        c?.queryItems = [
            URLQueryItem(name: "id", value: "lyft"),
            URLQueryItem(name: "destination[latitude]", value: String(p.latitude)),
            URLQueryItem(name: "destination[longitude]", value: String(p.longitude)),
        ]
        return c?.url
    }

    static let lyftAppStore = URL(string: "https://apps.apple.com/us/app/lyft/id529379082")!
}
