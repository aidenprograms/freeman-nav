import NavCore
import SwiftUI

/// Everything on top of the map while driving.
struct NavigationOverlay: View {
    @Environment(AppModel.self) private var model
    let session: NavigationSession
    let following: Bool
    let recenter: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            if !session.hasArrived {
                // The next turn always gets its full height first: nothing else on screen may shorten it.
                ManeuverBanner(session: session)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            if session.hasArrived {
                EmptyView()
            } else if session.isRerouting {
                Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                    .padding(.horizontal, Theme.Space.l).frame(minHeight: Theme.minTarget)
                    .glassSurface(in: Capsule())
                    .transition(.opacity)
            } else if let then = session.thenManeuver {
                Label { Text("Then") } icon: { Image(systemName: then.symbolName) }
                    .font(.headline)
                    .padding(.horizontal, Theme.Space.l).frame(minHeight: Theme.minTarget)
                    .glassSurface(in: Capsule())
                    .accessibilityLabel("Then \(then.spokenName)")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer()
            HStack(alignment: .bottom, spacing: Theme.Space.m) {
                if !session.hasArrived && !session.walking { SpeedCluster(result: session.speedLimit, currentMph: session.currentSpeedMph) }
                Spacer()
                if !following {
                    Button(action: recenter) {
                        Label("Recenter", systemImage: "location.north.line.fill")
                            .font(.headline)
                            .padding(.horizontal, Theme.Space.l).frame(minHeight: Theme.drivingTarget)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(in: Capsule(), interactive: true)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            if let trip = session.stories, let story = trip.nowPlaying, !session.hasArrived {
                StoryCard(story: story, onSkip: { trip.skip() }, onQuiet: { trip.quiet() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let ping = model.gas.ping, model.gas.pingVisible, !session.hasArrived {
                GasPingCard(ping: ping)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if session.hasArrived {
                ArrivedCard(name: session.destinationName, cost: model.finalCost(session)?.cost.trip.headline,
                            continueName: model.continueTo.map { $0.name ?? "your destination" },
                            onContinue: { Task { await model.continueAfterStop() } }, onDone: { model.endNavigation() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                TripBar(session: session)
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.bottom, Theme.Space.xs)
        .animation(.smooth(duration: 0.3), value: following)
        .animation(.smooth(duration: 0.3), value: session.isRerouting)
        .animation(.smooth(duration: 0.4), value: session.hasArrived)
        .animation(.smooth(duration: 0.3), value: session.stories?.nowPlaying?.id)
    }
}

extension NavigationSession {
    /// The maneuver right after the next one, when it comes so soon that the driver should know now.
    var thenManeuver: ManeuverKind? {
        let i = state.upcomingStep
        guard route.steps.indices.contains(i + 1), let next = upcomingStep else { return nil }
        let after = route.steps[i + 1]
        guard after.maneuver.kind != .arrive, after.maneuverDistance - next.maneuverDistance < 300 else { return nil }
        return after.maneuver.kind
    }
}

extension ManeuverKind {
    var spokenName: String {
        switch self {
        case .turnLeft: return "turn left"
        case .turnRight: return "turn right"
        case .sharpLeft: return "sharp left"
        case .sharpRight: return "sharp right"
        case .slightLeft: return "bear left"
        case .slightRight: return "bear right"
        case .keepLeft: return "keep left"
        case .keepRight: return "keep right"
        case .exitLeft: return "exit left"
        case .exitRight: return "exit right"
        case .exit: return "take the exit"
        case .uTurn: return "U-turn"
        case .merge: return "merge"
        case .roundabout: return "roundabout"
        case .arrive: return "arrive"
        case .depart, .continueStraight, .unknown: return "continue"
        }
    }
}

/// The next turn, readable at a glance: solid sign green (glass would wash out in sunlight),
/// a big arrow, the distance, the street, and lanes when OpenStreetMap has them.
struct ManeuverBanner: View {
    let session: NavigationSession
    @ScaledMetric(relativeTo: .largeTitle) private var arrow: CGFloat = 50

    var body: some View {
        if let step = session.upcomingStep {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: Theme.Space.l) {
                    Image(systemName: step.maneuver.kind.symbolName)
                        .font(.system(size: arrow, weight: .bold))
                        .frame(minWidth: arrow + 8)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(Format.distance(session.state.distanceToManeuver))
                            .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(title(for: step))
                            .font(.title2.weight(.semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Space.l + 2)
                .padding(.vertical, Theme.Space.l)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("In \(Format.distance(session.state.distanceToManeuver)), \(step.maneuver.kind.spokenName), \(title(for: step))")
                .accessibilityAddTraits(.updatesFrequently)

                if let lanes = session.upcomingLanes {
                    LaneStrip(guidance: lanes)
                        .padding(.vertical, Theme.Space.s + 2)
                        .frame(maxWidth: .infinity)
                        .background(Theme.signGreenDeep)
                }
            }
            .foregroundStyle(.white)
            .background(Theme.signGreen)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card - 4, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        }
    }

    private func title(for step: RouteStep) -> String {
        let m = step.maneuver
        if m.kind == .arrive { return session.destinationName }
        if let s = m.street { return StreetNormalizer.displayCase(StreetNormalizer.normalize(s)) }
        if let n = m.exitNumber { return "Exit \(n)" + (m.toward.map { " toward \($0)" } ?? "") }
        if let t = m.toward { return "Toward \(t)" }
        // Apple's own words only when they can't contradict the arrow: anything with a side, or
        // a side the parser corrected from the geometry, is shown as the parsed maneuver.
        let raw = step.instructionText.lowercased()
        if step.instructionText.isEmpty || m.kind.side != nil || raw.contains("left") || raw.contains("right") {
            let name = m.kind.spokenName
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return step.instructionText
    }
}

/// Lane arrows, lit where the lane is a good choice. Only shown when OSM has lane data: no data, no lanes.
struct LaneStrip: View {
    let guidance: LaneGuidance
    @ScaledMetric private var cell: CGFloat = 40

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(guidance.lanes.enumerated()), id: \.offset) { i, lane in
                if i > 0 {
                    Rectangle().fill(.white.opacity(0.35)).frame(width: 1.5, height: cell * 0.7)
                }
                ZStack {
                    ForEach(lane.indications, id: \.self) { ind in
                        Image(systemName: symbol(ind)).font(.system(size: cell * 0.55, weight: .bold))
                    }
                }
                .frame(width: cell, height: cell)
                .foregroundStyle(lane.recommended ? Color.white : Color.white.opacity(0.3))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Use lane \(guidance.lanes.enumerated().filter { $0.element.recommended }.map { String($0.offset + 1) }.joined(separator: " or ")) of \(guidance.lanes.count), counting from the left")
    }

    private func symbol(_ ind: String) -> String {
        switch ind {
        case "left", "sharp_left": return "arrow.turn.up.left"
        case "right", "sharp_right": return "arrow.turn.up.right"
        case "slight_left", "merge_to_left": return "arrow.up.left"
        case "slight_right", "merge_to_right": return "arrow.up.right"
        case "reverse": return "arrow.uturn.left"
        default: return "arrow.up"
        }
    }
}

/// Speed limit sign plus the current speed. An estimated limit is gray, has a "~" and says "estimate".
struct SpeedCluster: View {
    let result: SpeedLimitResult?
    let currentMph: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: Theme.Space.s) {
            if let r = result { SpeedLimitSign(result: r, currentMph: currentMph) }
            CurrentSpeed(mph: currentMph, over: isOver)
        }
    }

    private var isOver: Bool {
        guard let r = result, r.source == .posted else { return false }
        return currentMph > Double(r.mph) + 5
    }
}

struct SpeedLimitSign: View {
    let result: SpeedLimitResult
    let currentMph: Double
    @ScaledMetric private var width: CGFloat = 60

    var body: some View {
        let estimated = result.source == .estimated
        VStack(spacing: 0) {
            Text("SPEED\nLIMIT").font(.system(size: width * 0.15, weight: .heavy)).multilineTextAlignment(.center).lineSpacing(-2)
            Text(estimated ? "~\(result.mph)" : "\(result.mph)")
                .font(.system(size: width * (estimated ? 0.4 : 0.5), weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if estimated {
                Text("ESTIMATE").font(.system(size: width * 0.12, weight: .heavy))
            }
        }
        .foregroundStyle(estimated ? Color(white: 0.4) : .black)
        .padding(.vertical, width * 0.08)
        .frame(width: width)
        .background(.white, in: RoundedRectangle(cornerRadius: width * 0.14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: width * 0.1, style: .continuous)
            .strokeBorder(estimated ? Color(white: 0.55) : .black, style: StrokeStyle(lineWidth: 2.5, dash: estimated ? [5, 3] : []))
            .padding(3))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(estimated ? "Estimated speed limit, about \(result.mph)" : "Speed limit \(result.mph)")
    }
}

struct CurrentSpeed: View {
    let mph: Double
    let over: Bool
    @ScaledMetric private var size: CGFloat = 64

    var body: some View {
        VStack(spacing: -2) {
            Text("\(Int(mph.rounded()))")
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text("mph").font(.caption2.weight(.semibold)).foregroundStyle(over ? .white : .secondary)
        }
        .foregroundStyle(over ? .white : .primary)
        .frame(width: size, height: size)
        .glassSurface(in: Circle(), tint: over ? .red : nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(mph.rounded())) miles per hour\(over ? ", over the limit" : "")")
    }
}

struct TripBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: NavigationSession

    var body: some View {
        // At accessibility text sizes the times get the full width and the buttons drop below them.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.m)) : AnyLayout(HStackLayout(spacing: Theme.Space.l))
        layout {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                Text(Format.clock(session.arrivalDate))
                    .font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                Text("\(Format.duration(session.state.remainingTime)) · \(Format.distance(session.state.remainingDistance))")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                if session.tollWarning {
                    Label("Has tolls: no toll-free route", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                } else if let change = session.tollChange {
                    // Only after a reroute changed the tolls; never spoken.
                    Label(change, systemImage: "dollarsign.circle")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Arriving \(Format.clock(session.arrivalDate)), \(Format.duration(session.state.remainingTime)), \(Format.distance(session.state.remainingDistance)) left\(session.tollWarning ? ", route has tolls" : "")\(session.tollChange.map { ", \($0)" } ?? "")")
                // Trip cost: shown, never spoken. Tapping it lists the tolls and gas.
                if let cost = model.liveCost(session), let label = cost.drivingLabel {
                    Button { model.tollListCost = cost } label: {
                        Label(label, systemImage: "dollarsign.circle")
                            .font(.footnote.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(cost.trip.isFloor ? Color.orange : Color.secondary)
                            .frame(minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Trip cost estimate, \(label)")
                    .accessibilityHint("Shows tolls and gas")
                    .sheet(item: Binding(get: { model.tollListCost.map(IdentifiedCost.init) }, set: { model.tollListCost = $0?.cost })) {
                        TollListSheet(cost: $0.cost)
                    }
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: Theme.Space.l) {
            if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if model.share.isAvailable {
                Button { Task { await model.shareETA() } } label: {
                    Image(systemName: "person.wave.2.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: Theme.drivingTarget, height: Theme.drivingTarget)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share ETA")
            }
            if !session.walking {
                Button { model.showGas = true } label: {
                    Image(systemName: "fuelpump.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: Theme.drivingTarget, height: Theme.drivingTarget)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Gas stations")
            }
            Button(role: .destructive) { model.endNavigation() } label: {
                Text("End")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 84, minHeight: Theme.drivingTarget)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End route")
            }
        }
        .padding(.leading, Theme.Space.xl).padding(.trailing, Theme.Space.m).padding(.vertical, Theme.Space.m)
        .glassCard()
    }
}

struct ArrivedCard: View {
    let name: String
    /// The trip's estimated cost (drives only).
    var cost: String? = nil
    /// After a gas stop: where the trip goes next.
    var continueName: String? = nil
    var onContinue: () -> Void = {}
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: "flag.checkered")
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(Theme.signGreen, in: Circle())
                .accessibilityHidden(true)
            VStack(spacing: 2) {
                Text("You've arrived").font(.title2.weight(.bold))
                Text(name).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .accessibilityElement(children: .combine)
            if let cost {
                VStack(spacing: 2) {
                    Text("Estimated cost").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(cost).font(.headline).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let continueName {
                Button("Continue to \(continueName)", action: onContinue).buttonStyle(.primary)
                Button("Done", action: onDone).font(.headline).frame(minHeight: Theme.minTarget)
            } else {
                Button("Done", action: onDone).buttonStyle(.primary)
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity)
        .glassCard()
    }
}
