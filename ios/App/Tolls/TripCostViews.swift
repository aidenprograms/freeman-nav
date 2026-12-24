import MapKit
import NavCore
import SwiftUI

/// The cost line under a driving route: total, tolls and gas apart, and how it compares with the fastest route.
/// Tapping it lists each toll with its price and agency.
struct RouteCostLine: View {
    let cost: RouteCost
    /// "Saves $4.10, 12 min slower", against the fastest route; nil on the fastest route itself.
    let comparison: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.tollListCost = cost } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(cost.line)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(cost.trip.isFloor ? Color.orange : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let source = cost.priceLine() {
                    Text(source).font(.footnote)
                        .foregroundStyle(cost.quote?.area?.isOld(now: Date()) == true ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let comparison {
                    Text(comparison).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows each toll, its price and its agency")
        // Gas can't be priced yet: say exactly what's missing; tapping opens that field.
        if let missing = cost.missing {
            Button { model.carField = CarField(missing) } label: {
                Label(missing.hint, systemImage: "fuelpump")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens your car's settings")
        }
    }
}

/// Which car field to open from the route card.
enum CarField: Hashable, Identifiable {
    case mpg, cityMPG, highwayMPG, price, milesPerKWh, pricePerKWh
    var id: Self { self }

    init(_ m: VehicleCost.Missing) {
        switch m {
        case .mpgAndPrice, .mpg: self = .mpg
        case .price: self = .price
        case .highwayMPG: self = .highwayMPG
        case .cityMPG: self = .cityMPG
        case .kwhAndPrice, .milesPerKWh: self = .milesPerKWh
        case .pricePerKWh: self = .pricePerKWh
        }
    }
}

/// Each toll on the route: name, agency and price, plus what isn't included and any old prices.
struct TollListSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let cost: RouteCost

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if cost.trip.tolls.items.isEmpty {
                        Text(cost.trip.tolls.status == .unknown
                             ? "Apple Maps says this route has tolls, but Freeman Nav has no price for them."
                             : "No tolls on this route.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(cost.trip.tolls.items.enumerated()), id: \.offset) { _, item in
                        LabeledContent {
                            Text(item.price.map(TripCost.money) ?? "Price unknown")
                                .foregroundStyle(item.price == nil ? Color.orange : Color.primary)
                                .monospacedDigit()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                Text(item.agencyName).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("Tolls") } footer: {
                    Text(paymentNote).fixedSize(horizontal: false, vertical: true)
                }
                if !cost.trip.tolls.notIncluded.isEmpty {
                    Section("Not included") {
                        ForEach(cost.trip.tolls.notIncluded, id: \.self) { Text($0) }
                    }
                }
                let agencies = model.tolls.agencyNotes(Set(cost.trip.tolls.items.map(\.agency)))
                if !agencies.isEmpty {
                    Section("Sources") {
                        ForEach(agencies, id: \.id) { a in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(a.name).font(.subheadline.weight(.semibold))
                                Text(cost.trip.tolls.stale.contains(a.id) ? "Prices may have changed. Last checked \(a.checked)." : "Prices checked \(a.checked).")
                                    .font(.footnote)
                                    .foregroundStyle(cost.trip.tolls.stale.contains(a.id) ? Color.orange : Color.secondary)
                                if model.tolls.payment == TollPayment.none, let fee = a.noTransponder {
                                    Text(fee).font(.footnote).foregroundStyle(.secondary)
                                }
                                ForEach(a.sources, id: \.self) { s in
                                    if let url = URL(string: s) { Link(Self.linkLabel(url), destination: url).font(.footnote) }
                                }
                            }
                        }
                    }
                }
                if let e = cost.trip.energy {
                    Section {
                        LabeledContent("Estimated", value: TripCost.money(e))
                        if let q = cost.quote, cost.trip.energyWord == "gas" {
                            LabeledContent("Price per gallon", value: TripCost.money(q.price))
                        }
                    } header: { Text(cost.trip.energyWord == "gas" ? "Gas" : "Charging") } footer: {
                        if let q = cost.quote, q.source != .manual {
                            Text("\(q.text(now: Date()).prefix(1).uppercased() + q.text(now: Date()).dropFirst()). Weekly average retail prices from the U.S. Energy Information Administration; where only a region's price exists it's adjusted for this state's gas tax.")
                        }
                    }
                } else if let m = cost.missing {
                    Section("Gas") { Text(m.hint + ". Settings → Trip cost.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Trip cost")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// "ezdrivema.com: Toll Calculator", so two pages on one site don't look the same.
    static func linkLabel(_ url: URL) -> String {
        let host = (url.host() ?? "").replacingOccurrences(of: "www.", with: "")
        let page = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        let words = page.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        return words.isEmpty || words == "/" ? host : "\(host): \(words.prefix(1).uppercased() + words.dropFirst())"
    }

    private var paymentNote: String {
        guard let p = model.tolls.payment else {
            return "You haven't chosen how you pay tolls, so the card shows the lowest and highest price. Choose in Settings → Trip cost."
        }
        if p == .none { return "Priced at the pay-by-plate rate. Invoice and mailing fees are extra; see each agency below." }
        return "Priced for \(p.label). Normal 2-axle car."
    }
}

/// The trip cost block on the route card: the one-time payment question, "Add gas", the round trip, and reminders.
struct TripCostPanel: View {
    @Environment(AppModel.self) private var model
    @State private var askPayment = false
    @State private var showCar = false

    var body: some View {
        let store = model.tolls
        let selected = model.routeCosts.indices.contains(model.selectedRouteIndex) ? model.routeCosts[model.selectedRouteIndex] : nil
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.s) {
                if selected?.missing != nil || (selected == nil && !store.vehicle.isComplete) {
                    Button { showCar = true } label: { Label("Add gas", systemImage: "fuelpump") }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                if model.travelMode == .drive {
                    Button { model.showGas = true } label: { Label("Gas", systemImage: "fuelpump.fill") }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityLabel("Gas stations on this route")
                }
                if selected != nil {
                    if let r = model.roundTrip {
                        Text("Round trip: \(r.trip.headline)")
                            .font(.footnote.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Button { Task { await model.loadRoundTrip() } } label: {
                            if model.loadingRoundTrip { ProgressView().controlSize(.small) } else { Label("Round trip", systemImage: "arrow.triangle.2.circlepath") }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(model.loadingRoundTrip)
                    }
                }
            }
            if !store.vehicle.usesAreaPrice, store.vehicle.isComplete, store.vehicle.priceIsOld(now: Date()) {
                Button { showCar = true } label: {
                    Label("Gas price set \(store.vehicle.priceSet.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "a while ago"). Update it?",
                          systemImage: "clock.arrow.circlepath")
                        .font(.footnote)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            // Before leaving: only when the trip would end with under 40 miles of range.
            if let ping = model.gas.ping, ping.kind == .beforeLeaving, model.travelMode == .drive {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Label(ping.text, systemImage: "fuelpump.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Add stop") { Task { await model.addGasStop(ping.station) } }
                        Button("Not now") { model.gas.notNow() }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            } else if model.travelMode == .drive, model.gas.fuel.needsConfirm(now: Date()), let level = model.gas.levelText(store.vehicle) {
                Button { model.showGas = true } label: {
                    Label("\(level)? Tap to confirm.", systemImage: "fuelpump")
                        .font(.footnote)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if let stale = selected?.trip.tolls.stale, !stale.isEmpty {
                Label("Prices may have changed", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        .onAppear { maybeAsk(selected) }
        .onChange(of: model.routeCosts) { _, _ in maybeAsk(model.routeCosts.first ?? nil) }
        .confirmationDialog("How do you pay tolls?", isPresented: $askPayment, titleVisibility: .visible) {
            ForEach(TollPayment.allCases, id: \.self) { p in
                Button(p.label) { store.payment = p; model.refreshCosts() }
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Discounts depend on which state issued your tag. You can change this in Settings → Trip cost.")
        }
        .sheet(isPresented: $showCar) {
            NavigationStack { CarSettingsForm().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showCar = false; model.refreshCosts() } } } }
        }
    }

    /// Ask once, on the first route with tolls.
    private func maybeAsk(_ cost: RouteCost?) {
        guard model.tolls.payment == nil, !model.tolls.askedPayment, let c = cost, c.trip.tolls.status != .none else { return }
        model.tolls.askedPayment = true
        askPayment = true
    }
}

/// Settings → Trip cost.
struct TripCostSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.tolls
        Form {
            Section {
                Picker("Toll payment", selection: $store.payment) {
                    Text("Not chosen").tag(TollPayment?.none)
                    ForEach(TollPayment.allCases, id: \.self) { Text($0.label).tag(TollPayment?.some($0)) }
                }
            } header: { Text("Tolls") } footer: {
                Text("E-ZPass discounts often depend on which state issued the tag. With no transponder, tolls are priced at the pay-by-plate rate; invoice fees are extra. Until you choose, routes show the lowest and highest price.")
            }
            CarSettingsSections()
            FuelSettingsSection()
            FillUpsSection()
            Section {
                if store.history.isEmpty {
                    Text("No trips yet.").foregroundStyle(.secondary)
                }
                ForEach(store.history.prefix(50)) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.destination).font(.subheadline.weight(.semibold))
                        Text(r.total).font(.footnote).fixedSize(horizontal: false, vertical: true)
                        Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !store.history.isEmpty {
                    Button("Clear cost history", role: .destructive) { store.clearHistory() }
                }
            } header: { Text("Cost history") } footer: {
                Text("Estimates only, kept on this iPhone. Your route and location are never sent anywhere.")
            }
            if let d = store.data {
                Section {
                    ForEach(d.agencies, id: \.id) { a in
                        LabeledContent(a.name) {
                            Text(a.status == "unknown" ? "Price unknown" : "Checked \(a.checked)")
                                .foregroundStyle(a.status == "unknown" || d.stale(at: Date()).contains { $0.id == a.id } ? Color.orange : Color.secondary)
                        }
                    }
                } header: { Text("Toll prices") } footer: {
                    Text("From each agency's official rate pages; toll locations © OpenStreetMap contributors (ODbL). New price files are checked at most once a week.\(store.lastProblem.map { " \($0)" } ?? "")")
                }
            }
        }
        .navigationTitle("Trip cost")
        .onDisappear { model.refreshCosts() }
    }
}

/// The car form on its own (from "Add gas" on the route card).
struct CarSettingsForm: View {
    var focus: CarField? = nil
    var body: some View {
        Form { CarSettingsSections(focus: focus) }.navigationTitle("Your car")
    }
}

struct CarSettingsSections: View {
    @Environment(AppModel.self) private var model
    @State private var splitMPG = false
    /// Opened from "Add your MPG…" on the route card: that field gets the keyboard.
    var focus: CarField? = nil
    @FocusState private var focused: CarField?

    var body: some View {
        @Bindable var store = model.tolls
        Section {
            Picker("Car", selection: $store.vehicle.kind) {
                Text("Gas").tag(VehicleCost.Kind.gas)
                Text("Electric").tag(VehicleCost.Kind.electric)
            }
            .pickerStyle(.segmented)
            if store.vehicle.kind == .gas {
                Toggle("City and highway MPG", isOn: $splitMPG)
                if splitMPG {
                    NumberField(title: "City MPG", value: $store.vehicle.mpgCity).focused($focused, equals: .cityMPG)
                    NumberField(title: "Highway MPG", value: $store.vehicle.mpgHighway).focused($focused, equals: .highwayMPG)
                } else {
                    NumberField(title: "MPG", value: $store.vehicle.mpg).focused($focused, equals: .mpg)
                }
                Toggle("Use area price", isOn: Binding(get: { store.vehicle.usesAreaPrice },
                                                       set: { store.vehicle.useAreaPrice = $0 }))
                if store.vehicle.usesAreaPrice {
                    AreaPriceRow()
                } else {
                    NumberField(title: "Gas price per gallon", value: $store.vehicle.pricePerGallon, money: true).focused($focused, equals: .price)
                        .onChange(of: store.vehicle.pricePerGallon) { _, _ in store.vehicle.priceSet = Date() }
                }
            } else {
                NumberField(title: "Miles per kWh", value: $store.vehicle.milesPerKWh).focused($focused, equals: .milesPerKWh)
                NumberField(title: "Price per kWh", value: $store.vehicle.pricePerKWh, money: true).focused($focused, equals: .pricePerKWh)
                    .onChange(of: store.vehicle.pricePerKWh) { _, _ in store.vehicle.priceSet = Date() }
            }
            if !store.vehicle.usesAreaPrice, let d = store.vehicle.priceSet {
                LabeledContent("Price updated", value: d.formatted(date: .abbreviated, time: .omitted))
            }
        } header: { Text("Gas") } footer: {
            Text(store.vehicle.usesAreaPrice
                 ? "Cost = distance ÷ MPG × price. The price is the weekly average where each trip starts (U.S. Energy Information Administration), moved by your own fill-ups nearby. Your location stays on this iPhone."
                 : "Cost = distance ÷ MPG × price. With city and highway MPG, the split follows the route's average speed. Saved on this iPhone.")
        }
        .onAppear {
            splitMPG = store.vehicle.mpgCity != nil || store.vehicle.mpgHighway != nil || focus == .cityMPG || focus == .highwayMPG
            // "Add your gas price" (no area price here): the typed field has to be showing.
            if focus == .price, store.vehicle.usesAreaPrice { store.vehicle.useAreaPrice = false }
            if let focus {
                if focus == .milesPerKWh || focus == .pricePerKWh { store.vehicle.kind = .electric }
                Task { try? await Task.sleep(for: .milliseconds(450)); focused = focus }
            }
        }
        .onChange(of: splitMPG) { _, on in
            if on { store.vehicle.mpg = nil } else { store.vehicle.mpgCity = nil; store.vehicle.mpgHighway = nil }
        }
    }
}

private struct NumberField: View {
    let title: String
    @Binding var value: Double?
    var money = false
    @State private var text = ""

    var body: some View {
        LabeledContent(title) {
            TextField(money ? "$0.00" : "0", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 120)
                .onAppear { text = value.map { money ? String(format: "%.2f", $0) : String(format: "%g", $0) } ?? "" }
                .onChange(of: text) { _, t in
                    let v = Double(t.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "."))
                    value = v.flatMap { $0 > 0 && $0 < 1_000 ? $0 : nil }
                }
        }
    }
}

/// For `.sheet(item:)`.
struct IdentifiedCost: Identifiable {
    let cost: RouteCost
    var id: String { cost.line + String(cost.seconds) }
}

/// "Use area price" on: the price a trip starting here would use, and where it comes from.
struct AreaPriceRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let here = (model.carLocation ?? model.location.lastLocation).map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        let q = model.gasPrices.quote(at: here, grade: model.gas.fuelGrade, vehicle: model.tolls.vehicle)
        if let q, q.source != .manual {
            LabeledContent {
                Text(TripCost.money(q.price)).monospacedDigit()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Area price")
                    Text(q.text(now: Date()))
                        .font(.footnote)
                        .foregroundStyle(q.area?.isOld(now: Date()) == true ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(here == nil ? "The area price is found where each trip starts." : "No area price here. Turn off Use area price to type one.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
