import Foundation

public struct RouteStep: Sendable, Equatable {
    public var maneuver: Maneuver
    public var instructionText: String
    /// Meters along the route where this step's maneuver happens.
    public var maneuverDistance: Double
    /// Turn angle used to check the instruction (positive = right), if computable.
    public var turnAngle: Double?
    /// The parser could not read the text and used the turn angle instead.
    public var usedAngleFallback: Bool
    /// Text and geometry disagreed about the side; geometry won. Log these.
    public var sideDisagreement: Bool

    public init(maneuver: Maneuver, instructionText: String, maneuverDistance: Double, turnAngle: Double? = nil,
                usedAngleFallback: Bool = false, sideDisagreement: Bool = false) {
        self.maneuver = maneuver; self.instructionText = instructionText; self.maneuverDistance = maneuverDistance
        self.turnAngle = turnAngle; self.usedAngleFallback = usedAngleFallback; self.sideDisagreement = sideDisagreement
    }
}

/// A route in NavCore terms. The app builds it from MKRoute via `NavRoute.build`.
public struct NavRoute: Sendable, Equatable {
    public var polyline: Polyline
    public var steps: [RouteStep]
    /// MapKit's traffic-aware travel time for the whole route, seconds.
    public var expectedTravelTime: Double

    public init(polyline: Polyline, steps: [RouteStep], expectedTravelTime: Double) {
        self.polyline = polyline; self.steps = steps; self.expectedTravelTime = expectedTravelTime
    }

    public var length: Double { polyline.length }

    /// Builds a route from MapKit step polylines and instruction strings.
    /// Builds a route from steps whose polylines BEGIN at their maneuver point. For MapKit data use
    /// `fromMapKit`, which converts MapKit's convention to this one.
    /// - Parameters:
    ///   - stepPolylines: one coordinate list per step, in order, each starting at its maneuver.
    ///   - instructions: MKRoute.Step.instructions, same count.
    public static func build(stepPolylines: [[Coordinate]], instructions: [String], expectedTravelTime: Double) -> NavRoute {
        precondition(stepPolylines.count == instructions.count, "one instruction per step")
        var all: [Coordinate] = []
        var stepStart: [Double] = []
        var running = 0.0
        for pts in stepPolylines {
            stepStart.append(running)
            running += Polyline(pts).length
            var p = pts
            if let last = all.last, let first = p.first, Geo.distance(last, first) < 0.5 { p.removeFirst() }
            all += p
        }
        let line = Polyline(all)
        let scale = running > 0 ? line.length / running : 1   // absorbs tiny joins between steps
        var steps: [RouteStep] = []
        for (i, text) in instructions.enumerated() {
            let isFirst = i == 0, isLast = i == instructions.count - 1
            let d = isLast ? line.length : stepStart[i] * scale
            let angle = (isFirst || isLast) ? nil : turnAngle(on: line, at: d)
            let r = InstructionParser.parse(text, turnAngle: angle, isFirst: isFirst, isLast: isLast)
            steps.append(RouteStep(maneuver: r.maneuver, instructionText: text, maneuverDistance: d, turnAngle: angle,
                                   usedAngleFallback: r.usedAngleFallback, sideDisagreement: r.sideDisagreement))
        }
        return NavRoute(polyline: line, steps: steps, expectedTravelTime: expectedTravelTime)
    }

    /// Builds a route from MKRoute.Step data. MapKit's convention, measured on real Boston drives and
    /// walks (2026-12-23): each step's polyline is the road LEADING UP TO that step's maneuver, which
    /// happens at the polyline's end. The first step is the start; the last ends at the destination.
    /// (Until 1.0.7 the app read the steps the other way, which put each maneuver one turn early.)
    public static func fromMapKit(stepPolylines: [[Coordinate]], instructions: [String], expectedTravelTime: Double) -> NavRoute {
        let n = stepPolylines.count
        guard n >= 2, n == instructions.count, let end = stepPolylines.last(where: { !$0.isEmpty })?.last else {
            return build(stepPolylines: stepPolylines, instructions: instructions, expectedTravelTime: expectedTravelTime)
        }
        // Re-cut so that piece i starts at maneuver i: start -> maneuver 1, maneuver i -> maneuver i+1, then the arrival point.
        var pieces: [[Coordinate]] = [stepPolylines[0] + stepPolylines[1]]
        for i in 1..<(n - 1) { pieces.append(stepPolylines[i + 1]) }
        pieces.append([end])
        return build(stepPolylines: pieces, instructions: instructions, expectedTravelTime: expectedTravelTime)
    }

    /// Signed angle between the stretch before and the stretch after distance d. Positive = right.
    public static func turnAngle(on line: Polyline, at d: Double, span: Double = 25) -> Double? {
        guard d - 3 > 0, d + 3 < line.length else { return nil }
        let inB = line.bearing(from: max(0, d - span), to: max(0, d - 1))
        let outB = line.bearing(from: min(line.length, d + 1), to: min(line.length, d + span))
        return Geo.angleDiff(from: inB, to: outB)
    }
}
