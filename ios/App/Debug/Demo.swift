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
        case tripCost = "trip-cost", tollList = "toll-list", tripCostSettings = "trip-cost-settings"
        case transitPreview = "transit-preview", transitTrip = "transit-trip", nearby
        case regional
        case storyCard = "story-card", stories, journal, myStories = "my-stories"
        case gas, gasPing = "gas-ping"
        /// Trip cost with each car setup (1.0.14). Run in this order: cost-restart sets nothing and shows what
        /// cost-split saved, as after closing and reopening the app.
        case costNone = "cost-none", costMPG = "cost-mpg", costPrice = "cost-price", costBoth = "cost-both"
        case costSplit = "cost-split", costRestart = "cost-restart"
    }

    static var requested: Scenario? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demo"), args.indices.contains(i + 1) else { return nil }
        return Scenario(rawValue: args[i + 1])
    }
    static var isRunning: Bool { requested != nil }

    /// Screens with no map or route on them: the screenshot script gives these 3 seconds.
    static let mapless: Set<Scenario> = [.settings, .recorder, .take, .stories, .journal, .myStories, .tripCostSettings]
    /// When the map camera last finished moving (ContentView sets it).
    @MainActor static var cameraSettledAt: Date?

    /// Tells the screenshot script the screen is ready: writes Documents/demo-ready once the scenario has run
    /// (routes loaded), the map camera has been still for a second, and tiles have had a moment to draw.
    /// The script waits at most 28 seconds for it either way.
    @MainActor
    static func markReady(_ s: Scenario) async {
        if !mapless.contains(s) {
            let start = Date()
            while Date().timeIntervalSince(start) < 20 {
                if let t = cameraSettledAt, Date().timeIntervalSince(t) >= 1 { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .milliseconds(1500))   // map tiles and Look Around after the camera stops
        } else {
            try? await Task.sleep(for: .milliseconds(300))    // one layout pass for the sheet
        }
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? Data(s.rawValue.utf8).write(to: dir.appendingPathComponent("demo-ready"))
    }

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

    static var harvard: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 42.3736, longitude: -71.1190),
                                                    addressDictionary: ["City": "Cambridge", "State": "MA"]))
        item.name = "Harvard Square"
        return item
    }

    /// A saved Transitous plan (Boston Common to Harvard Square), moved to start in a few minutes.
    /// The first ride is shown live and 2 minutes late, so both tags appear.
    static func transitOptions() -> [TransitItinerary] {
        guard let url = Bundle.main.url(forResource: "demo-transit-plan", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              var its = try? TransitousDecoder.itineraries(data, fetchedAt: Date()), let first = its.first else { return [] }
        let shift = Date().addingTimeInterval(180).timeIntervalSince(first.departure.scheduled)
        func move(_ t: inout TransitTime) { t.scheduled += shift; t.live = t.live.map { $0 + shift } }
        for i in its.indices {
            for j in its[i].legs.indices {
                move(&its[i].legs[j].departure); move(&its[i].legs[j].arrival)
                for k in its[i].legs[j].intermediateStops.indices {
                    if its[i].legs[j].intermediateStops[k].arrival != nil { move(&its[i].legs[j].intermediateStops[k].arrival!) }
                    if its[i].legs[j].intermediateStops[k].departure != nil { move(&its[i].legs[j].intermediateStops[k].departure!) }
                }
            }
        }
        if let j = its[0].legs.firstIndex(where: \.isTransit) {
            for side in [true, false] {
                var t = side ? its[0].legs[j].departure : its[0].legs[j].arrival
                t.live = t.scheduled + 120; t.source = .transitous; t.updatedAt = Date()
                if side { its[0].legs[j].departure = t } else { its[0].legs[j].arrival = t }
            }
        }
        return its
    }

    /// A sample car for the Trip cost screens: E-ZPass MA, 32 mpg, $3.09 a gallon.
    @MainActor
    static func seedCar(_ model: AppModel) {
        model.tolls.payment = .ezpassMA
        model.tolls.askedPayment = true
        var car = VehicleCost(); car.mpg = 32; car.pricePerGallon = 3.09; car.priceSet = Date()
        model.tolls.vehicle = car
    }

    @MainActor
    static func run(_ s: Scenario, model: AppModel) async {
        model.carLocation = start
        seedFavorites(model)
        await model.gasPrices.ready()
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
        case .tripCost, .tollList:
            seedCar(model)
            await model.choose(logan)
            if s == .tollList { model.tollListCost = model.routeCosts.first ?? nil }
        case .costNone, .costMPG, .costPrice, .costBoth, .costSplit:
            model.tolls.payment = nil
            model.tolls.askedPayment = true
            var car = VehicleCost()
            if s == .costMPG || s == .costBoth { car.mpg = 32 }
            if s == .costPrice || s == .costBoth || s == .costSplit { car.pricePerGallon = 3.09; car.priceSet = Date() }
            if s == .costSplit { car.mpgCity = 26; car.mpgHighway = 35 }
            model.tolls.vehicle = car
            await model.choose(logan)
        case .costRestart:
            await model.choose(logan)
        case .tripCostSettings:
            seedCar(model)
            model.showSettings = true
            model.settingsPath = [.tripCost]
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
            if s == .arrival { seedCar(model) }
            // MPG only: the area price fills in, so the driving bar shows the gas estimate.
            if s == .driving { var car = VehicleCost(); car.mpg = 32; model.tolls.vehicle = car }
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
        case .transitPreview, .transitTrip:
            model.transit.showDemo(transitOptions())
            model.travelMode = .transit
            await model.choose(harvard)
            if s == .transitTrip { model.startTransitTrip() }
        case .nearby:
            model.showNearby = true
        case .regional:
            // Live data end to end: the published Rides MTD files, next weekday 9:00 in Mount Carmel, Illinois.
            model.carLocation = CLLocation(latitude: 38.403131, longitude: -87.769779)
            let library = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 38.415279, longitude: -87.761672)))
            library.name = "Mount Carmel Library"
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "America/Chicago")!
            var day = cal.startOfDay(for: Date().addingTimeInterval(86400))
            while cal.isDateInWeekend(day) || [24, 25].contains(cal.component(.day, from: day)) && cal.component(.month, from: day) == 12 {
                day = cal.date(byAdding: .day, value: 1, to: day)!
            }
            model.travelMode = .transit
            await model.choose(library)
            model.transit.when = .departAt(cal.date(byAdding: .hour, value: 9, to: day)!)
            await model.transit.replan()
        case .gas, .gasPing:
            seedCar(model)
            model.gas.fuel.tankGallons = 13
            model.gas.fuel.setLevel(0.22, now: Date())
            await model.choose(fenway)
            let now = Date()
            func st(_ id: String, _ name: String, _ price: Double?, _ hours: Double, _ detour: Double, members: Bool = false) -> GasStation {
                GasStation(id: id, name: name, coordinate: Coordinate(lat: 42.35 + Double(id.count) * 0.001, lon: -71.08), price: price,
                           priceUpdated: price == nil ? nil : now.addingTimeInterval(-hours * 3600), detourMinutes: detour,
                           detourMiles: detour / 60 * 25, membersOnly: members)
            }
            let list = [st("a", "Mobil", 3.19, 3, 2), st("bb", "Shell", 3.39, 9, 1), st("ccc", "Gulf", 2.99, 6, 4),
                        st("dddd", "Sunoco", 3.29, 60, 3), st("eeeee", "Citgo", nil, 0, 2), st("ffffff", "Costco Gasoline", 2.79, 5, 6, members: true)]
            let ping = s == .gasPing ? GasPing(kind: .bestStop, station: list[2],
                                               text: "Gulf, $2.99, about 4 min detour. Cheapest of 6 stations found.") : nil
            if s == .gasPing {
                guard model.selectedRoute != nil else { return }
                model.startNavigation()
                guard let session = model.session else { return }
                let r = session.route
                let d = max(30, r.polyline.length / 3)
                let course = r.polyline.bearing(from: d - 20, to: d)
                for back in [60.0, 40, 20, 0] {
                    let fix = CLLocation(coordinate: r.polyline.coordinate(at: d - back).cl, altitude: 10, horizontalAccuracy: 5,
                                         verticalAccuracy: 5, course: course, speed: 13, timestamp: Date())
                    model.carLocation = fix
                    session.handle(location: fix)
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            model.gas.demo(stations: list, ping: ping)
            if s == .gas { model.showGas = true }
        case .storyCard:
            await model.choose(fenway)
            guard model.selectedRoute != nil else { return }
            model.startNavigation()
            guard let session = model.session else { return }
            let r = session.route
            let d = max(30, r.polyline.length / 3)
            let course = r.polyline.bearing(from: d - 20, to: d)
            for back in [60.0, 40, 20, 0] {
                let fix = CLLocation(coordinate: r.polyline.coordinate(at: d - back).cl, altitude: 10, horizontalAccuracy: 5,
                                     verticalAccuracy: 5, course: course, speed: 13, timestamp: Date())
                model.carLocation = fix
                session.handle(location: fix)
                try? await Task.sleep(for: .milliseconds(150))
            }
            session.demo(lanes: nil, limit: SpeedLimitResult(mph: 30, source: .posted, segmentId: 0), mph: 29)
            let trip = StoryTrip(store: model.stories, pack: model.voicePack, train: false)
            session.stories = trip
            trip.demo(nowPlaying: demoStories[0])
        case .stories:
            model.stories.level = .some
            model.showSettings = true
            model.settingsPath = [.stories]
        case .journal:
            model.stories.demo(journal: demoStories, myStory: nil)
            model.showSettings = true
            model.settingsPath = [.stories, .journal]
        case .myStories:
            model.stories.demo(journal: [], myStory: ("Grandpa's diner", "Grandpa ran the diner on this corner for thirty years. Pie was a quarter.", "Mom",
                                                      CLLocationCoordinate2D(latitude: 42.3551, longitude: -71.0654)))
            model.showSettings = true
            model.settingsPath = [.stories, .myStories]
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

    static let demoStories: [Story] = [
        Story(id: "boston-molasses", title: "The Great Molasses Flood", area: "Boston", lat: 42.3683, lon: -71.0560, radius: 600,
              category: .water, long: ["On January 15, 1919, a tank of molasses burst."], short: ["In 1919 a molasses tank burst."],
              sources: [StorySource(title: "Great Molasses Flood", url: "https://en.wikipedia.org/wiki/Great_Molasses_Flood", license: "CC BY-SA 4.0 (Wikipedia)")]),
        Story(id: "cambridge-smoots", title: "364.4 Smoots", area: "Cambridge", lat: 42.3546, lon: -71.0913, radius: 700,
              category: .people, long: ["In October 1958, an MIT freshman lay down on the Harvard Bridge."], short: ["The bridge is 364.4 smoots long."],
              sources: [StorySource(title: "Smoot", url: "https://en.wikipedia.org/wiki/Smoot", license: "CC BY-SA 4.0 (Wikipedia)")]),
        Story(id: "boston-citgo", title: "The Citgo Sign", area: "Boston", lat: 42.3489, lon: -71.0954, radius: 600,
              category: .places, long: ["The sign went up in 1965."], short: ["The sign went up in 1965."],
              sources: [StorySource(title: "Citgo sign", url: "https://en.wikipedia.org/wiki/Citgo_sign", license: "CC BY-SA 4.0 (Wikipedia)")]),
    ]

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
