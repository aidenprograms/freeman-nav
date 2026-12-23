import MapKit
import NavCore
import SwiftUI

// MARK: - Shared pieces

extension Color {
    /// GTFS hex like "da291c" (no #). nil for anything else.
    init?(transitHex: String?) {
        guard let h = transitHex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")), h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

extension TransitRoute {
    var tint: Color { Color(transitHex: color) ?? Theme.route }
    var textTint: Color { Color(transitHex: textColor) ?? .white }
}

extension TransitMode {
    var symbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .bus, .coach: return "bus.fill"
        case .subway: return "tram.fill.tunnel"
        case .tram: return "tram.fill"
        case .rail: return "train.side.front.car"
        case .ferry: return "ferry.fill"
        case .other: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        }
    }
}

extension TransitLeg {
    var tint: Color { route.tint }
    var textTint: Color { route.textTint }
    var symbol: String { mode.symbol }
    var minutes: Int { max(1, Int((arrival.scheduled.timeIntervalSince(departure.scheduled) / 60).rounded())) }
}

/// "Live" in green or "Scheduled" in gray, so no time is ever ambiguous.
struct TimeTag: View {
    let time: TransitTime
    let now: Date

    var body: some View {
        let label = time.label(at: now)
        let unofficial = label == .live && (time.source?.isUnofficial ?? false)
        Text(unofficial ? "Live (unofficial)" : label.rawValue)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color(label))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color(label).opacity(0.14), in: Capsule())
            .accessibilityLabel(unofficial ? "Live time from an unofficial source" : label.rawValue)
    }

    private func color(_ l: TransitTime.Label) -> Color {
        switch l {
        case .live: return Theme.accent
        case .scheduled: return .secondary
        case .cancelled, .skipped: return .red
        }
    }
}

/// A route badge in the agency's own color: "Red", "22", "BNSF". Walking shows as a figure and minutes.
struct RouteChip: View {
    let mode: TransitMode
    let route: TransitRoute
    var walkMinutes = 0

    init(leg: TransitLeg) { mode = leg.mode; route = leg.route; walkMinutes = leg.minutes }
    init(mode: TransitMode, route: TransitRoute) { self.mode = mode; self.route = route }

    var body: some View {
        if mode.isTransit {
            HStack(spacing: 3) {
                Image(systemName: mode.symbol).font(.caption.weight(.bold))
                Text(route.displayName).font(.caption.weight(.bold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(route.textTint)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(route.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(route.displayName) \(mode.rawValue)")
        } else {
            HStack(spacing: 1) {
                Image(systemName: "figure.walk").font(.caption.weight(.semibold))
                Text("\(walkMinutes)").font(.caption.weight(.semibold)).monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Walk \(walkMinutes) minutes")
        }
    }
}

func clock(_ t: TransitTime, at stop: TransitStop, now: Date, reference: Date? = nil) -> String {
    TransitClock.format(t.shown(at: now), zone: stop.timeZone, deviceZone: .current, reference: reference ?? now)
}

/// "Red Line in 6 min" when it leaves soon; "Mount Carmel Aces at 9:00 AM CT" when it's more than 90 min away.
private func boardingLine(_ leg: TransitLeg, now: Date) -> String {
    let t = leg.departure.shown(at: now)
    if t.timeIntervalSince(now) > 90 * 60 { return "\(leg.route.displayName) at \(clock(leg.departure, at: leg.from, now: now))" }
    let c = TransitClock.countdown(to: t, now: now)
    return "\(leg.route.displayName) \(c == "Now" ? "now" : "in " + c)"
}

private func warningText(_ w: TransferWarning, in it: TransitItinerary) -> String {
    switch w {
    case .cancelled(let i): return "\(it.legs[i].route.displayName) is cancelled. Plan again for other options."
    case .missed(let i, let s): return "You'll likely miss \(it.legs[i].route.displayName) by \(max(1, s / 60)) min. Plan again for other options."
    case .tight(let i, _): return "Tight connection to \(it.legs[i].route.displayName)."
    }
}

// MARK: - Options on the route card

struct TransitOptionsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let t = model.transit
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            WhenPicker()
            if t.isLoading && t.itineraries.isEmpty {
                HStack(spacing: Theme.Space.s) { ProgressView(); Text("Finding transit…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 64)
            } else if let p = t.problem {
                Label(p, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                AppleMapsButton()
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { ctx in
                    VStack(spacing: Theme.Space.xs) {
                        ForEach(t.itineraries.prefix(5)) { it in
                            ItineraryRow(itinerary: it, selected: it.id == t.selected?.id, now: ctx.date) { t.selectedID = it.id }
                        }
                    }
                }
                if let n = t.liveNote { Text(n).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            TransitCredit()
        }
        .task(id: model.destination.map { "\($0.placemark.coordinate.latitude),\($0.placemark.coordinate.longitude)" }) {
            await t.liveLoop()
        }
    }
}

private struct WhenPicker: View {
    @Environment(AppModel.self) private var model
    @State private var kind = 0
    @State private var date = Date().addingTimeInterval(1800)

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Picker("When", selection: $kind) {
                Text("Leave now").tag(0)
                Text("Depart at").tag(1)
                Text("Arrive by").tag(2)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            if kind != 0 {
                DatePicker("Time", selection: $date, in: Date().addingTimeInterval(-3600)..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
            }
            Spacer(minLength: 0)
        }
        .onAppear(perform: sync)
        .onChange(of: model.transit.when) { _, _ in sync() }
        .onChange(of: kind) { old, new in if old != new, !matchesStore { apply() } }
        .onChange(of: date) { old, new in if old != new, !matchesStore { apply() } }
    }

    private func sync() {
        switch model.transit.when {
        case .now: kind = 0
        case .departAt(let d): kind = 1; date = d
        case .arriveBy(let d): kind = 2; date = d
        }
    }

    /// True when the picker already shows the store's choice (no new plan needed).
    private var matchesStore: Bool {
        switch (kind, model.transit.when) {
        case (0, .now): return true
        case (1, .departAt(let d)), (2, .arriveBy(let d)): return d == date
        default: return false
        }
    }

    private func apply() {
        let t = model.transit
        switch kind {
        case 1: t.when = .departAt(date)
        case 2: t.when = .arriveBy(date)
        default: t.when = .now
        }
        Task { await t.replan() }
    }
}

private struct ItineraryRow: View {
    let itinerary: TransitItinerary
    let selected: Bool
    let now: Date
    let action: () -> Void

    var body: some View {
        let it = itinerary
        let first = it.transitLegs.first
        Button(action: action) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text(Format.duration(it.expectedArrival(at: now).shown(at: now).timeIntervalSince(it.departure.shown(at: now))))
                            .font(.title3.weight(.bold)).monospacedDigit()
                        Text("\(clock(it.departure, at: it.legs.first!.from, now: now)) – \(clock(it.expectedArrival(at: now), at: it.legs.last!.to, now: now, reference: it.departure.scheduled))")
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                    FlowChips(legs: it.legs)
                    if let first {
                        HStack(spacing: Theme.Space.xs) {
                            Text(boardingLine(first, now: now))
                                .font(.footnote.weight(.semibold))
                            TimeTag(time: first.departure, now: now)
                            if it.transfers > 0 { Text("· \(it.transfers) transfer\(it.transfers == 1 ? "" : "s")").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    ForEach(Array(TransferCheck.warnings(it, now: now).enumerated()), id: \.offset) { _, w in
                        Label(warningText(w, in: it), systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if it.hasCancelledLeg {
                        Label("Part of this trip is cancelled.", systemImage: "xmark.octagon.fill").font(.footnote.weight(.semibold)).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .padding(.horizontal, Theme.Space.m).padding(.vertical, Theme.Space.s + 2)
            .background(selected ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Leg chips with chevrons between them; wraps onto more lines when needed.
private struct FlowChips: View {
    let legs: [TransitLeg]
    var body: some View {
        let shown = legs.filter { $0.isTransit || $0.minutes >= 1 }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { chips(shown) }
            VStack(alignment: .leading, spacing: 4) { ForEach(shown.indices, id: \.self) { RouteChip(leg: shown[$0]) } }
        }
    }
    @ViewBuilder private func chips(_ shown: [TransitLeg]) -> some View {
        ForEach(shown.indices, id: \.self) { i in
            if i > 0 { Image(systemName: "chevron.compact.right").font(.caption).foregroundStyle(.tertiary) }
            RouteChip(leg: shown[i])
        }
    }
}

struct AppleMapsButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button {
            model.destination?.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit])
        } label: {
            Label("Open in Apple Maps", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity, minHeight: Theme.minTarget)
        }
        .buttonStyle(.secondary(.primary))
    }
}

/// Transitous's usage policy asks for a visible link to its sources and OpenStreetMap credit.
struct TransitCredit: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("Transit data:")
            Link("Transitous sources", destination: URL(string: "https://transitous.org/sources/")!)
            Text("·")
            Link("© OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
        }
        .font(.caption2).foregroundStyle(.secondary)
        .lineLimit(2).minimumScaleFactor(0.8)
    }
}

// MARK: - The trip, step by step

struct TransitTripPanel: View {
    @Environment(AppModel.self) private var model
    @State private var showWalkSteps: Set<Int> = []

    var body: some View {
        let t = model.transit
        TimelineView(.periodic(from: .now, by: 10)) { ctx in
            let now = ctx.date
            if let it = model.transitTrip.flatMap({ id in t.itineraries.first { $0.id == id } }) {
                VStack(spacing: 0) {
                    header(it, now: now)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: Theme.Space.m) {
                            ForEach(Array(TransferCheck.warnings(it, now: now).enumerated()), id: \.offset) { _, w in
                                Label(warningText(w, in: it), systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                                    .padding(Theme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
                            }
                            ForEach(alerts(it)) { a in AlertRow(alert: a) }
                            ForEach(it.legs.indices, id: \.self) { i in
                                LegView(leg: it.legs[i], board: it.legs[i].isTransit ? t.boards[t.boardKey(for: it.legs[i])] : nil,
                                        reference: it.departure.scheduled, now: now,
                                        stepsShown: showWalkSteps.contains(i)) {
                                    if showWalkSteps.contains(i) { showWalkSteps.remove(i) } else { showWalkSteps.insert(i) }
                                }
                            }
                            ArrivalRow(it: it, destination: model.destination?.name ?? "Destination", now: now)
                            if let n = t.liveNote { Text(n).font(.footnote).foregroundStyle(.orange) }
                            AgencyNotes(it: it, metraLive: t.metraLive, now: now)
                            AppleMapsButton()
                            TransitCredit()
                        }
                        .padding(Theme.Space.l)
                    }
                }
            } else {
                Text("This trip is no longer available.").padding()
            }
        }
        .glassCard()
        .task { await t.liveLoop() }
    }

    private func alerts(_ it: TransitItinerary) -> [TransitAlert] {
        var seen = Set<String>()
        return (it.legs.flatMap(\.alerts) + model.transit.agencyAlerts).filter { seen.insert($0.header).inserted }
    }

    private func header(_ it: TransitItinerary, now: Date) -> some View {
        let arrive = it.expectedArrival(at: now)
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(model.destination?.name ?? "Trip").font(.headline).lineLimit(2)
                Text("Arrive \(clock(arrive, at: it.legs.last!.to, now: now))").font(.title3.weight(.bold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.xs) {
                    TimeTag(time: arrive, now: now)
                    if let d = arrive.delayMinutes(at: now), d != 0 {
                        Text(d > 0 ? "\(d) min late" : "\(-d) min early").font(.caption.weight(.semibold)).foregroundStyle(d > 0 ? .orange : Theme.accent)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.share.isAvailable {
                CardIconButton(symbol: model.share.trip == nil ? "person.wave.2" : "person.wave.2.fill",
                               label: model.share.trip == nil ? "Share ETA" : "Sharing ETA", tint: Theme.accent) {
                    Task { await model.shareTransitETA() }
                }
                .disabled(model.share.trip != nil)
            }
            CardIconButton(symbol: "xmark", label: "End trip") { model.endTransitTrip() }
        }
        .padding(Theme.Space.l)
    }
}

private struct LegView: View {
    let leg: TransitLeg
    let board: [BoardDeparture]?
    let reference: Date
    let now: Date
    let stepsShown: Bool
    let toggleSteps: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: leg.symbol)
                .font(.body.weight(.bold))
                .foregroundStyle(leg.isTransit ? leg.textTint : .secondary)
                .frame(width: 36, height: 36)
                .background(leg.isTransit ? leg.tint : Color.primary.opacity(0.08), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                if leg.isTransit { transit } else { walk }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var walk: some View {
        Text("Walk \(leg.minutes) min\(leg.distance.map { " · " + Format.distance($0) } ?? "") to \(leg.to.name == "END" ? "your destination" : leg.to.name)")
            .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        if !leg.steps.isEmpty {
            Button(stepsShown ? "Hide walking steps" : "Walking steps", action: toggleSteps).font(.footnote.weight(.semibold))
            if stepsShown {
                ForEach(leg.steps.indices, id: \.self) { i in
                    let s = leg.steps[i]
                    Text("\(direction(s.direction))\(s.street.isEmpty ? "" : " on \(s.street)") · \(Format.distance(s.meters))")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var transit: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.xs) {
                RouteChip(leg: leg)
                if let h = leg.route.headsign { Text("to \(h)").font(.subheadline.weight(.semibold)).lineLimit(1) }
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                RouteChip(leg: leg)
                if let h = leg.route.headsign { Text("to \(h)").font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true) }
            }
        }
        HStack(spacing: Theme.Space.xs) {
            Text("Board at \(leg.from.name)\(leg.from.track.map { " · Track \($0)" } ?? "")").font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: Theme.Space.xs) {
            Text(clock(leg.departure, at: leg.from, now: now, reference: reference)).font(.headline).monospacedDigit()
            TimeTag(time: leg.departure, now: now)
            if leg.departure.label(at: now) == .live || leg.departure.label(at: now) == .scheduled {
                Text(TransitClock.countdown(to: leg.departure.shown(at: now), now: now)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            if let d = leg.departure.delayMinutes(at: now), d != 0 {
                Text(d > 0 ? "\(d) min late" : "\(-d) min early").font(.footnote.weight(.semibold)).foregroundStyle(d > 0 ? .orange : Theme.accent)
            }
        }
        if let board, !board.isEmpty {
            let next = board.prefix(3)
            Text("Next here: " + next.map { "\(TransitClock.countdown(to: $0.time, now: now))\($0.isLive(at: now) ? "" : " (sched.)")" }.joined(separator: ", "))
                .font(.footnote).foregroundStyle(.secondary)
            Text(next.contains { $0.isLive(at: now) } ? "Live arrivals at this stop" : "Scheduled")
                .font(.caption2.weight(.bold)).foregroundStyle(next.contains { $0.isLive(at: now) } ? Theme.accent : .secondary)
        }
        if !leg.intermediateStops.isEmpty {
            Text("Ride \(leg.intermediateStops.count + 1) stop\(leg.intermediateStops.isEmpty ? "" : "s")").font(.footnote).foregroundStyle(.secondary)
        }
        HStack(spacing: Theme.Space.xs) {
            Text("Get off at \(leg.to.name) · \(clock(leg.arrival, at: leg.to, now: now, reference: reference))").font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            TimeTag(time: leg.arrival, now: now)
        }
    }

    private func direction(_ d: String) -> String {
        switch d {
        case "LEFT": return "Turn left"
        case "RIGHT": return "Turn right"
        case "SLIGHTLY_LEFT": return "Bear left"
        case "SLIGHTLY_RIGHT": return "Bear right"
        case "HARD_LEFT": return "Sharp left"
        case "HARD_RIGHT": return "Sharp right"
        case "UTURN_LEFT", "UTURN_RIGHT": return "Turn around"
        case "DEPART": return "Start"
        case "ELEVATOR": return "Take the elevator"
        case "STAIRS": return "Take the stairs"
        default: return "Continue"
        }
    }
}

private struct ArrivalRow: View {
    let it: TransitItinerary
    let destination: String
    let now: Date
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: "flag.checkered").font(.body.weight(.bold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(Theme.signGreen, in: Circle())
            Text("\(destination) · \(clock(it.expectedArrival(at: now), at: it.legs.last!.to, now: now, reference: it.departure.scheduled))")
                .font(.subheadline.weight(.semibold))
        }
    }
}

private struct AlertRow: View {
    let alert: TransitAlert
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Button { open.toggle() } label: {
                Label(alert.header, systemImage: alert.severity == .severe ? "exclamationmark.octagon.fill" : "exclamationmark.bubble.fill")
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    .foregroundStyle(alert.severity == .info ? Color.primary : .orange)
            }
            .buttonStyle(.plain)
            if open, let d = alert.details { Text(d).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(Theme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous))
    }
}

/// Notices the agencies' terms ask for, shown only for agencies in this trip.
private struct AgencyNotes: View {
    @Environment(AppModel.self) private var model
    let it: TransitItinerary
    let metraLive: Bool?
    let now: Date

    private var regionalNotes: [String] {
        let tags = Set(it.transitLegs.compactMap(\.trip?.feedTag).filter { $0.hasPrefix("rg-") })
        return tags.sorted().compactMap { model.transit.regional.agency(tag: $0) }.map { a in
            let live = a.liveStatus == "live" ? "live times from its own feed" : "schedule only"
            let credit = a.credit == "MassDOT" ? " Data provided by MassDOT." : ""
            return "\(a.name): official schedule, updated weekly; \(live).\(credit) The map shows a straight line between stops."
        }
    }
    var body: some View {
        let feeds = Set(it.transitLegs.compactMap(\.trip?.feed))
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if feeds.contains(.metra) {
                let updated = it.transitLegs.filter { $0.trip?.feed == .metra }.compactMap(\.departure.updatedAt).max()
                Text(metraLive == false ? "Metra: schedule only (live times not set up yet)."
                     : "Metra data \(updated.map { "updated " + TransitClock.format($0, zone: nil, deviceZone: .current) } ?? "from the schedule"), obtained from Metra and redistributed through Freeman Nav's server. Freeman Nav is not sponsored, affiliated or operated by Metra, and times may not be accurate, complete or timely.")
            }
            if it.transitLegs.contains(where: { $0.departure.source == .amtraker || $0.arrival.source == .amtraker }) {
                Text("Amtrak live times from Amtraker, an unofficial service not affiliated with Amtrak.")
            }
            if feeds.contains(.cta) { Text("CTA live arrivals are shown per stop. Freeman Nav is not affiliated with or endorsed by CTA.") }
            if feeds.contains(.mbta) { Text("MBTA data provided by MassDOT.") }
            ForEach(regionalNotes, id: \.self) { Text($0) }
        }
        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Nearby departures

struct NearbyDeparturesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var departures: [TransitDeparture] = []
    @State private var problem: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                List {
                    if !model.favorites.items.isEmpty || !model.transit.recents.isEmpty {
                        Section("Plan a trip") {
                            ForEach(model.favorites.items + model.transit.recents.filter { r in !model.favorites.items.contains { $0.name == r.name } }) { f in
                                Button { dismiss(); Task { model.travelMode = .transit; await model.choose(f.mapItem) } } label: {
                                    Label(f.name, systemImage: model.favorites.items.contains(f) ? "star.fill" : "clock.arrow.circlepath")
                                }
                            }
                        }
                    }
                    Section {
                        if loading && departures.isEmpty { ProgressView() }
                        if let problem { Text(problem).foregroundStyle(.secondary) }
                        if !loading && problem == nil && departures.isEmpty { Text("No departures nearby in the next while.").foregroundStyle(.secondary) }
                        ForEach(Array(departures.filter { $0.time.shown(at: ctx.date) > ctx.date }.prefix(40).enumerated()), id: \.offset) { _, d in
                            DepartureRow(d: d, now: ctx.date)
                        }
                    } header: { Text("Departing near you") } footer: { TransitCredit() }
                }
            }
            .navigationTitle("Nearby")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await load() }
            .task {
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }

    private func load() async {
        guard let here = (model.carLocation ?? model.location.lastLocation)?.coordinate else {
            problem = "Waiting for your location."; loading = false; return
        }
        do {
            // Start a little in the past so late (live) departures still show, then drop anything gone.
            async let regional = model.transit.regional.departures(near: here, now: Date())
            var found: [TransitDeparture] = []
            var failure: Error?
            do {
                found = try await TransitClient.shared.stopTimes(near: here, radius: 500, time: Date().addingTimeInterval(-300), count: 60)
            } catch { failure = error }
            let local = await regional
            if found.isEmpty && local.isEmpty, let failure { throw failure }
            departures = (found + local)
                .filter { $0.time.shown(at: Date()) > Date() && !$0.time.cancelled }
                .sorted { $0.time.shown(at: Date()) < $1.time.shown(at: Date()) }
            problem = nil
        } catch {
            problem = (error as? LocalizedError)?.errorDescription ?? "Couldn't load departures."
        }
        loading = false
    }
}

private struct DepartureRow: View {
    let d: TransitDeparture
    let now: Date
    var body: some View {
        HStack(spacing: Theme.Space.m) {
            RouteChip(mode: d.mode, route: d.route)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.route.headsign ?? d.route.longName ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(d.stop.name + (d.stop.track.map { " · Track \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(TransitClock.countdown(to: d.time.shown(at: now), now: now)).font(.subheadline.weight(.bold)).monospacedDigit()
                TimeTag(time: d.time, now: now)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings

struct TransitSettingsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("amtrakerLive") private var amtraker = true

    var body: some View {
        Section {
            Toggle("Amtrak live times (unofficial)", isOn: $amtraker)
            NavigationLink("Transit data and credits") { TransitCreditsView() }
        } header: { Text("Transit") } footer: {
            Text("Amtrak live times come from Amtraker, an unofficial service, and are used only when Transitous has none. Metra shows its schedule until its live-data key is set up.")
        }
    }
}

struct TransitCreditsView: View {
    var body: some View {
        List {
            Section("Trip planning") {
                Link("Transitous (transitous.org)", destination: URL(string: "https://transitous.org/")!)
                Link("Transitous data sources", destination: URL(string: "https://transitous.org/sources/")!)
                Link("© OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                Link("Support Transitous", destination: URL(string: "https://transitous.org/donate/")!)
            }
            Section("Live times") {
                Text("MBTA: data provided by MassDOT. Freeman Nav is not an agent or partner of MassDOT or the MBTA.")
                Text("CTA: data provided by CTA. Freeman Nav is not affiliated with or endorsed by CTA.")
                Text("Metra: obtained from Metra and redistributed through Freeman Nav's server. Not sponsored, affiliated or operated by Metra; data may not be accurate, complete or timely.")
                Text("Suburban buses: data from the Suburban Bus Division of the RTA, used under its license.")
                Text("Amtrak: live times from Amtraker (an unofficial service, not affiliated with Amtrak) when Transitous has none.")
                Text("Regional buses in Massachusetts, Illinois and Evansville: the agencies' official schedules, updated weekly. Massachusetts data provided by MassDOT.")
            }
            .font(.footnote)
            Section {
                Text("Every time is labeled Live or Scheduled. Live means a source reported this exact trip in the last few minutes; anything older, or any time we can't match to your trip, is shown as Scheduled.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Transit data")
    }
}
