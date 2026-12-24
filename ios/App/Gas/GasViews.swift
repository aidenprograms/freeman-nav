import MapKit
import NavCore
import SwiftUI

/// The Gas button's list: stations on the route (driving or previewing) or around here, best / cheapest / closest.
struct GasSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sort: GasAdvisor.Sort = .best

    var body: some View {
        @Bindable var gas = model.gas
        let vehicle = model.tolls.vehicle
        let mpg = vehicle.rangeMPG ?? 25
        let fill = max(1, (gas.fuel.tankGallons ?? 12) - (gas.fuel.gallons(mpg: vehicle.rangeMPG) ?? (gas.fuel.tankGallons ?? 12) / 2))
        let list = GasAdvisor.ranked(gas.stations, by: sort, gallons: fill, mpg: mpg, now: Date(), includeMembers: gas.includeMembers)
        NavigationStack {
            List {
                if let level = gas.levelText(vehicle) {
                    Section {
                        Label(level, systemImage: "fuelpump.fill")
                        if gas.fuel.needsConfirm(now: Date()) {
                            FuelConfirmRow()
                        }
                    }
                }
                Section {
                    Picker("Fuel", selection: $gas.grade) {
                        ForEach(GasStore.Grade.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Sort", selection: $sort) {
                        Text("Best").tag(GasAdvisor.Sort.best)
                        Text("Cheapest").tag(GasAdvisor.Sort.cheapest)
                        Text("Closest").tag(GasAdvisor.Sort.closest)
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    if gas.searching && gas.stations.isEmpty {
                        HStack { ProgressView(); Text("Finding stations…").foregroundStyle(.secondary) }
                    } else if list.isEmpty {
                        Text("No stations found.").foregroundStyle(.secondary)
                    }
                    ForEach(list) { s in
                        GasRow(station: s, among: gas.stations, fill: fill, mpg: mpg) {
                            Task { await model.addGasStop(s); dismiss() }
                        }
                    }
                } footer: {
                    footer
                }
            }
            .navigationTitle("Gas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await model.searchGas() }
        }
    }

    @ViewBuilder private var footer: some View {
        let gas = model.gas
        switch gas.source {
        case .google(let n)?:
            Text("Prices from Google, \(n) stations found. Savings are against the middle price of those stations, after the gas used on the detour. Detours are estimates.\(gas.includeMembers ? "" : " Members-only stations are hidden (Settings → Trip cost).")")
        case .apple(let why)?:
            Text("\(why) Stations from Apple Maps, without prices.")
        case nil:
            EmptyView()
        }
    }
}

private struct GasRow: View {
    let station: GasStation
    let among: [GasStation]
    let fill: Double
    let mpg: Double
    let onAdd: () -> Void

    var body: some View {
        let now = Date()
        let fresh = among.filter { $0.priceIsFresh(now: now) }.compactMap(\.price)
        let saving = GasAdvisor.median(fresh).flatMap { station.priceIsFresh(now: now) ? GasAdvisor.netSavings(station, median: $0, gallons: fill, mpg: mpg) : nil }
        HStack(alignment: .center, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(station.price.map { String(format: "$%.2f", $0) } ?? "No price")
                        .font(.title3.weight(.bold)).monospacedDigit()
                        .foregroundStyle(station.price == nil ? .secondary : .primary)
                    Text(GasAdvisor.age(station, now: now))
                        .font(.footnote)
                        .foregroundStyle(station.price != nil && !station.priceIsFresh(now: now) ? .orange : .secondary)
                }
                Text("About \(Int(station.detourMinutes.rounded())) min detour\(station.isOpen ? "" : " · closed now")")
                    .font(.footnote).foregroundStyle(station.isOpen ? Color.secondary : Color.orange)
                if let saving, saving >= 0.5 {
                    Text(String(format: "Saves about $%.2f", saving)).font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                if station.membersOnly {
                    Text("Members only").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Add stop", action: onAdd)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .frame(minHeight: Theme.minTarget)
                .accessibilityLabel("Add stop at \(station.name)")
        }
        .padding(.vertical, 2)
    }
}

/// "Is that still right?" after 2 weeks or 300 miles.
struct FuelConfirmRow: View {
    @Environment(AppModel.self) private var model
    @State private var fillUp = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Is this still about right? It's been a while since you set it.").font(.footnote)
            HStack {
                Button("Yes") { model.gas.fuel.setLevel(model.gas.fraction(model.tolls.vehicle) ?? 0.5, now: Date()) }
                if model.isParked { Button("Filled up") { fillUp = true } }
                FuelLevelMenu()
            }
            .buttonStyle(.bordered)
        }
        .sheet(isPresented: $fillUp) { FillUpSheet() }
    }
}

struct FuelLevelMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Menu("Set level") {
            ForEach([(1.0, "Full"), (0.75, "¾"), (0.5, "½"), (0.25, "¼"), (0.125, "⅛")], id: \.0) { f, name in
                Button(name) { model.gas.fuel.setLevel(f, now: Date()) }
            }
        }
    }
}

/// Fuel settings, under Trip cost.
struct FuelSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var tank = ""
    @State private var fillUp = false

    var body: some View {
        @Bindable var gas = model.gas
        Section {
            LabeledContent("Tank size (gallons)") {
                TextField("0", text: $tank)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
                    .onAppear { tank = gas.fuel.tankGallons.map { String(format: "%g", $0) } ?? "" }
                    .onChange(of: tank) { _, t in
                        let v = Double(t.replacingOccurrences(of: ",", with: "."))
                        gas.fuel.tankGallons = v.flatMap { $0 >= 2 && $0 <= 60 ? $0 : nil }
                    }
            }
            if let level = gas.levelText(model.tolls.vehicle) {
                LabeledContent("Now", value: level)
            }
            HStack {
                if model.isParked { Button("Filled up") { fillUp = true } }
                FuelLevelMenu().disabled(gas.fuel.tankGallons == nil)
            }
            .buttonStyle(.bordered)
            .sheet(isPresented: $fillUp) { FillUpSheet() }
            Picker("Fuel", selection: $gas.grade) {
                ForEach(GasStore.Grade.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Show members-only stations", isOn: $gas.includeMembers)
        } header: { Text("Fuel") } footer: {
            Text("The level is an estimate: it goes down by the miles you drive with the app, using your MPG. Without a tank size you'll never get a low-fuel warning; the Gas button still works. Station prices are kept only for the current trip.")
        }
    }
}

/// While driving: one short suggestion, only in a quiet moment (never near a turn, over a direction or a story).
struct GasPingCard: View {
    @Environment(AppModel.self) private var model
    let ping: GasPing

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Label(ping.text, systemImage: "fuelpump.fill")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.m) {
                Button { Task { await model.addGasStop(ping.station) } } label: {
                    Text("Add stop").font(.headline).frame(maxWidth: .infinity, minHeight: Theme.drivingTarget - 8)
                }
                .buttonStyle(.borderedProminent)
                Button { model.gas.notNow() } label: {
                    Text("Not now").font(.headline).frame(maxWidth: .infinity, minHeight: Theme.drivingTarget - 8)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(Theme.Space.l)
        .glassCard()
        .accessibilityElement(children: .contain)
    }
}

/// "Filled up" (parked only): what was paid and the grade, and optionally a full tank. The price is kept only on
/// this iPhone and used as a difference from that week's area average for trips starting nearby.
struct FillUpSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var grade: GasStore.Grade = .regular
    @State private var tankFull = true
    @State private var question: FillUps.Check?
    @FocusState private var focused: Bool

    private var here: Coordinate? {
        model.location.lastLocation.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
    }
    private var price: Double? { Double(text.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ".")) }
    private var estimate: Double? { here.flatMap { model.gasPrices.area(at: $0, grade: FuelGrade(rawValue: grade.rawValue) ?? .regular)?.price } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Price per gallon") {
                        TextField("$0.00", text: $text)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
                            .focused($focused)
                    }
                    Picker("Fuel", selection: $grade) {
                        ForEach(GasStore.Grade.allCases) { Text($0.label).tag($0) }
                    }
                    if model.gas.fuel.tankGallons != nil {
                        Toggle("Tank is full now", isOn: $tankFull)
                    }
                } footer: {
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
            }
            .navigationTitle("Filled up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { trySave() }.disabled(price == nil && !(tankFull && model.gas.fuel.tankGallons != nil))
                }
            }
            .alert(alertTitle, isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } })) {
                switch question {
                case .impossible(let s?):
                    Button("Use \(TripCost.money(s))") { text = String(format: "%.2f", s); question = nil; save(s) }
                    Button("Edit", role: .cancel) { question = nil }
                case .confirm:
                    Button("Save") { if let p = price { save(p) } }
                    Button("Edit", role: .cancel) { question = nil }
                default:
                    Button("Edit", role: .cancel) { question = nil }
                }
            } message: { Text(alertMessage) }
            .onAppear {
                grade = model.gas.grade
                focused = true
            }
        }
    }

    private var note: String {
        if here == nil { return "Your location isn't available, so only the tank level can be saved." }
        if estimate == nil { return "There's no area price here to compare with, so only the tank level can be saved." }
        return "Kept only on this iPhone. Your price is compared with this week's area average, and the difference is used for trips starting within about 15 miles, fading out over 3 months."
    }

    private var alertTitle: String {
        if case .impossible = question { return "That doesn't look like a price per gallon" }
        return "Is \(price.map(TripCost.money) ?? "that") right?"
    }
    private var alertMessage: String {
        switch question {
        case .impossible(let s?): return "Did you mean \(TripCost.money(s))?"
        case .impossible: return "Enter the price per gallon, like 3.39."
        case .confirm(let p):
            return "That's \(abs(p))% \(p < 0 ? "below" : "above") this week's area average of \(estimate.map(TripCost.money) ?? "?")."
        default: return ""
        }
    }

    private func trySave() {
        guard let p = price else { save(nil); return }
        let c = FillUps.check(price: p, estimate: estimate)
        if c == .ok { save(p) } else { question = c }
    }

    private func save(_ p: Double?) {
        if tankFull, model.gas.fuel.tankGallons != nil { model.gas.fuel.filledUp(now: Date()) }
        if let p, let here, estimate != nil, case .ok = FillUps.check(price: p, estimate: nil) {
            model.gasPrices.addFillUp(price: p, grade: FuelGrade(rawValue: grade.rawValue) ?? .regular, at: here)
        }
        question = nil
        dismiss()
    }
}

/// Settings → Trip cost: the fill-ups saved on this iPhone, which can be deleted.
struct FillUpsSection: View {
    @Environment(AppModel.self) private var model
    @State private var fillUp = false

    var body: some View {
        let store = model.gasPrices
        Section {
            if store.fillUps.isEmpty {
                Text("None yet.").foregroundStyle(.secondary)
            }
            ForEach(store.fillUps.prefix(30)) { f in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(TripCost.money(f.price)) \(f.grade.rawValue)").font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text("\(f.price >= f.estimate ? "+" : "−")\(TripCost.money(abs(f.price - f.estimate))) vs. area average · \(f.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .onDelete { idx in store.deleteFillUps(Set(idx.map { Array(store.fillUps.prefix(30))[$0].id })) }
            if model.isParked {
                Button("Add a fill-up") { fillUp = true }
            }
            if !store.fillUps.isEmpty {
                Button("Delete all fill-ups", role: .destructive) { store.deleteAllFillUps() }
            }
        } header: { Text("Your fill-ups") } footer: {
            Text("Used only with Use area price on, for trips starting within about 15 miles. Kept only on this iPhone. Station prices from the Gas button are never used here.")
        }
        .sheet(isPresented: $fillUp) { FillUpSheet() }
    }
}
