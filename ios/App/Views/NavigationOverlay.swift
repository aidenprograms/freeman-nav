import NavCore
import SwiftUI

struct NavigationOverlay: View {
    @Environment(AppModel.self) private var model
    let session: NavigationSession

    var body: some View {
        VStack(spacing: 0) {
            ManeuverBanner(session: session)
                .padding(.horizontal, 10)
                .padding(.top, 4)
            if session.isRerouting {
                Label("Rerouting…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
            }
            Spacer()
            HStack(alignment: .bottom) {
                SpeedLimitSign(result: session.speedLimit, currentMph: session.currentSpeedMph)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            if session.hasArrived {
                ArrivedCard(name: session.destinationName) { model.endNavigation() }
                    .padding(.horizontal, 12).padding(.bottom, 8)
            } else {
                TripBar(session: session)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
    }
}

struct ManeuverBanner: View {
    let session: NavigationSession

    var body: some View {
        if let step = session.upcomingStep {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: step.maneuver.kind.symbolName)
                        .font(.system(size: 44, weight: .bold))
                        .frame(width: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.distance(session.state.distanceToManeuver))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                        Text(title(for: step))
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                if let lanes = session.upcomingLanes {
                    LaneStrip(guidance: lanes)
                }
            }
            .foregroundStyle(.white)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.06, green: 0.32, blue: 0.20)))
            .shadow(radius: 8, y: 4)
        }
    }

    private func title(for step: RouteStep) -> String {
        let m = step.maneuver
        if m.kind == .arrive { return "Arrive at \(session.destinationName)" }
        if let s = m.street { return StreetNormalizer.displayCase(StreetNormalizer.normalize(s)) }
        if let n = m.exitNumber { return "Exit \(n)" + (m.toward.map { " toward \($0)" } ?? "") }
        if let t = m.toward { return "Toward \(t)" }
        return step.instructionText.isEmpty ? "Continue" : step.instructionText
    }
}

/// Lane arrows, lit where the lane is a good choice. Only shown when OSM has lane data.
struct LaneStrip: View {
    let guidance: LaneGuidance

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(guidance.lanes.enumerated()), id: \.offset) { _, lane in
                ZStack {
                    ForEach(lane.indications, id: \.self) { ind in
                        Image(systemName: symbol(ind)).font(.title3.weight(.bold))
                    }
                }
                .frame(width: 38, height: 38)
                .foregroundStyle(lane.recommended ? Color.white : Color.white.opacity(0.32))
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(lane.recommended ? 0.25 : 0.12)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Use lanes \(guidance.lanes.enumerated().filter { $0.element.recommended }.map { String($0.offset + 1) }.joined(separator: ", ")) from the left")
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

/// US-style speed limit sign. Gray with "~" when the limit is an estimate from road type.
struct SpeedLimitSign: View {
    let result: SpeedLimitResult?
    let currentMph: Double

    var body: some View {
        if let r = result {
            let estimated = r.source == .estimated
            let over = !estimated && currentMph > Double(r.mph) + 5
            VStack(spacing: 0) {
                Text("SPEED").font(.system(size: 9, weight: .heavy))
                Text("LIMIT").font(.system(size: 9, weight: .heavy))
                Text(estimated ? "~\(r.mph)" : "\(r.mph)")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(estimated ? Color.secondary : (over ? Color.red : Color.black))
            .frame(width: 58, height: 74)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(over ? Color.red : Color.black.opacity(estimated ? 0.3 : 1), lineWidth: 2.5).padding(3))
            .shadow(radius: 3)
            .accessibilityLabel(estimated ? "Estimated speed limit \(r.mph)" : "Speed limit \(r.mph)")
        }
    }
}

struct TripBar: View {
    @Environment(AppModel.self) private var model
    let session: NavigationSession

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.clock(session.arrivalDate)).font(.title2.bold())
                Text("arrival").font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.duration(session.state.remainingTime)).font(.title3.weight(.semibold))
                Text(Format.distance(session.state.remainingDistance)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.share.isAvailable {
                Button { Task { await model.shareETA() } } label: {
                    Image(systemName: "square.and.arrow.up").font(.title3)
                }
                .buttonStyle(.bordered)
                .clipShape(Circle())
                .accessibilityLabel("Share ETA")
            }
            Button(role: .destructive) { model.endNavigation() } label: {
                Text("End").bold().padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct ArrivedCard: View {
    let name: String
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text("You've arrived").font(.title2.bold())
            Text(name).foregroundStyle(.secondary)
            Button("Done", action: onDone).buttonStyle(.borderedProminent).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}
