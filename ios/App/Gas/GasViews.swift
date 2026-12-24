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
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Is this still about right? It's been a while since you set it.").font(.footnote)
            HStack {
                Button("Yes") { model.gas.fuel.setLevel(model.gas.fraction(model.tolls.vehicle) ?? 0.5, now: Date()) }
                Button("Filled up") { model.gas.fuel.filledUp(now: Date()) }
                FuelLevelMenu()
            }
            .buttonStyle(.bordered)
        }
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
                Button("Filled up") { gas.fuel.filledUp(now: Date()) }
                FuelLevelMenu()
            }
            .buttonStyle(.bordered)
            .disabled(gas.fuel.tankGallons == nil)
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
