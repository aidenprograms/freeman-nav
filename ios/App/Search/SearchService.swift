import MapKit
import Observation

/// Autocomplete with MKLocalSearchCompleter, resolution with MKLocalSearch.
@Observable
final class SearchService: NSObject, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private(set) var completions: [MKLocalSearchCompletion] = []
    private(set) var query: String = ""

    func setQuery(_ q: String) {
        query = q
        completer.queryFragment = q
        if q.isEmpty { completions = [] }
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func setRegion(around c: CLLocationCoordinate2D) {
        completer.region = MKCoordinateRegion(center: c, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        completions = Array(completer.results.prefix(12))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        completions = []
    }

    func resolve(_ completion: MKLocalSearchCompletion) async throws -> MKMapItem? {
        let response = try await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start()
        return response.mapItems.first
    }

    func search(_ text: String, near c: CLLocationCoordinate2D?) async throws -> [MKMapItem] {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        if let c { req.region = MKCoordinateRegion(center: c, latitudinalMeters: 50_000, longitudinalMeters: 50_000) }
        return try await MKLocalSearch(request: req).start().mapItems
    }
}

/// Saved places, stored locally as JSON in UserDefaults.
struct Favorite: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var latitude: Double
    var longitude: Double
    var address: String?
    /// Phone number or email to pre-fill a shared-ETA text when navigating here.
    var autoShareRecipient: String?

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var mapItem: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = name
        return item
    }
}

@Observable
final class FavoritesStore {
    private let key = "favorites.v1"
    private(set) var items: [Favorite] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Favorite].self, from: data) {
            items = decoded
        }
    }

    func add(_ f: Favorite) { items.append(f); save() }
    func remove(_ f: Favorite) { items.removeAll { $0.id == f.id }; save() }
    func update(_ f: Favorite) {
        if let i = items.firstIndex(where: { $0.id == f.id }) { items[i] = f; save() }
    }
    func matching(_ item: MKMapItem) -> Favorite? {
        let c = item.placemark.coordinate
        return items.first { abs($0.latitude - c.latitude) < 0.0003 && abs($0.longitude - c.longitude) < 0.0003 }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}
