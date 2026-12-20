import CoreLocation
import MapKit
import NavCore

/// Finds a name for where a trip ended early: the closest point of interest, else the short street address.
@MainActor
enum TripEndPlace {
    /// Gives up after `timeout` seconds, so a slow lookup can't keep the trip (and its location) online.
    static func name(at location: CLLocation, timeout: Double = 8) async -> String? {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            let lookup = Task { once.finish(await find(location)) }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                lookup.cancel()
                once.finish(nil)
            }
        }
    }

    private static func find(_ location: CLLocation) async -> String? {
        if let place = await pointOfInterest(location) { return place }
        return await address(location)
    }

    private static func pointOfInterest(_ location: CLLocation) async -> String? {
        let request = MKLocalPointsOfInterestRequest(center: location.coordinate, radius: TripEnd.placeRadius)
        // MapKit also throws when there is simply nothing nearby.
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        return TripEnd.closestPlace(response.mapItems.map { ($0.name, Coordinate($0.placemark.coordinate)) },
                                    to: Coordinate(location.coordinate))
    }

    private static func address(_ location: CLLocation) async -> String? {
        if #available(iOS 26.0, *) {
            guard let item = try? await MKReverseGeocodingRequest(location: location)?.mapItems.first else { return nil }
            return TripEnd.shortAddress(street: item.address?.shortAddress, city: item.addressRepresentations?.cityName)
        }
        guard let p = try? await CLGeocoder().reverseGeocodeLocation(location).first, let road = p.thoroughfare else { return nil }
        return TripEnd.shortAddress(street: [p.subThoroughfare, road].compactMap { $0 }.joined(separator: " "), city: p.locality)
    }

    /// Resumes a continuation exactly once, whichever of the lookup or the timeout finishes first.
    private final class Once {
        private var continuation: CheckedContinuation<String?, Never>?
        init(_ c: CheckedContinuation<String?, Never>) { continuation = c }
        func finish(_ value: String?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }
}
