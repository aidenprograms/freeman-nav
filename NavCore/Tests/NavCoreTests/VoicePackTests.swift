import XCTest
@testable import NavCore

final class VoicePackTests: XCTestCase {
    /// Every fixed phrase at half a second, plus one street.
    private func pack(without missing: Set<String> = [], streets: [String] = ["massachusetts avenue"], seconds: Double = 0.5) -> VoicePackManifest {
        var clips: [String: VoicePackManifest.Clip] = [:]
        for k in PhraseBank.allFixedTokens.map(\.key) + streets.map({ "street:\($0)" }) where !missing.contains(k) {
            clips[k] = .init(file: "clips/\(clips.count).m4a", duration: seconds)
        }
        return VoicePackManifest(format: 1, clips: clips)
    }

    private let left = Maneuver(kind: .turnLeft, street: "Massachusetts Ave")

    func testPlaysEveryTokenInOrder() {
        let plan = pack().plan(for: PhraseComposer.utterance(distance: .quarterMile, maneuver: left, then: Maneuver(kind: .keepRight)))
        XCTAssertEqual(plan?.keys, ["dist.quarterMile", "man.turn_left", "conn.onto", "street:massachusetts avenue", "conn.then", "man.keep_right"])
        XCTAssertEqual(plan?.droppedStreets, [])
    }

    func testDurationAddsRealClipsAndGaps() {
        let u = PhraseComposer.utterance(distance: .quarterMile, maneuver: left)
        XCTAssertEqual(pack(seconds: 0.7).plan(for: u)!.duration, 4 * 0.7 + 3 * 0.06, accuracy: 1e-9)
        XCTAssertEqual(VoicePackDurationEstimator(manifest: pack(seconds: 0.7)).duration(of: u), 4 * 0.7 + 3 * 0.06, accuracy: 1e-9)
    }

    func testMissingStreetIsSaidByTheIPhoneVoiceByDefault() {
        let m = Maneuver(kind: .turnLeft, street: "Elm St")
        let plan = pack(seconds: 0.5).plan(for: PhraseComposer.utterance(distance: .ft500, maneuver: m, then: Maneuver(kind: .turnRight)))!
        XCTAssertEqual(plan.keys, ["dist.ft500", "man.turn_left", "conn.onto", "street:elm street", "conn.then", "man.turn_right"])
        let clip = VoicePlan.Part.clip(.init(file: "x", duration: 0.5))
        XCTAssertEqual(plan.parts.map { if case .spoken(let t) = $0 { return t } else { return "clip" } },
                       ["clip", "clip", "clip", "Elm Street", "clip", "clip"])
        XCTAssertEqual(plan.droppedStreets, [])
        XCTAssertEqual(plan.duration, 5 * clip.estimatedDuration + VoicePlan.Part.spoken("Elm Street").estimatedDuration + 5 * VoicePlan.gap, accuracy: 1e-9)
        XCTAssertGreaterThan(VoicePackDurationEstimator(manifest: pack()).duration(of: PhraseComposer.utterance(distance: .ft500, maneuver: m)),
                             VoicePackDurationEstimator(manifest: pack(), streets: .leaveOut).duration(of: PhraseComposer.utterance(distance: .ft500, maneuver: m)))
        // A street the pack has is always its own clip.
        XCTAssertFalse(pack().plan(for: PhraseComposer.utterance(distance: nil, maneuver: left))!.parts.contains(.spoken("Massachusetts Avenue")))
    }

    func testMissingStreetIsLeftOutWithItsConnector() {
        let m = Maneuver(kind: .turnLeft, street: "Elm St")
        let plan = pack().plan(for: PhraseComposer.utterance(distance: .ft500, maneuver: m, then: Maneuver(kind: .turnRight)), streets: .leaveOut)
        XCTAssertEqual(plan?.keys, ["dist.ft500", "man.turn_left", "conn.then", "man.turn_right"])
        XCTAssertEqual(plan?.droppedStreets, ["elm street"])
        let toward = pack().plan(for: PhraseComposer.utterance(distance: nil, maneuver: Maneuver(kind: .keepLeft, toward: "Salem")), streets: .leaveOut)
        XCTAssertEqual(toward?.keys, ["man.keep_left"])
        // "onto" isn't needed once the street is gone, so its absence doesn't matter either.
        XCTAssertEqual(pack(without: ["conn.onto"]).plan(for: PhraseComposer.utterance(distance: nil, maneuver: m), streets: .leaveOut)?.keys, ["man.turn_left"])
    }

    func testMissingFixedPhraseUsesIPhoneVoiceForWholeSentence() {
        let u = PhraseComposer.utterance(distance: .quarterMile, maneuver: left)
        for k in ["dist.quarterMile", "man.turn_left", "conn.onto"] {
            let p = pack(without: [k])
            XCTAssertNil(p.plan(for: u), k)
            XCTAssertEqual(VoicePackDurationEstimator(manifest: p).duration(of: u), DefaultDurationEstimator().duration(of: u))
            XCTAssertEqual(p.missingFixed.map(\.key), [k])
        }
        XCTAssertNil(pack().plan(for: Utterance(tokens: [])))
    }

    /// Whatever is missing, a clip plan never changes the side or swaps in another maneuver.
    func testPlanNeverChangesTheManeuver() {
        for kind in ManeuverKind.allCases {
            for missing in [Set<String>(), ["street:massachusetts avenue"], ["conn.onto"], ["man.turn_left"], ["man.turn_right"]] {
                let u = PhraseComposer.utterance(distance: .ft300, maneuver: Maneuver(kind: kind, street: "Massachusetts Ave"))
                guard let plan = pack(without: missing).plan(for: u) else { continue }
                let wanted = u.tokens.map(\.key).filter { !$0.hasPrefix("street:") && !$0.hasPrefix("conn.") }
                XCTAssertEqual(plan.keys.filter { !$0.hasPrefix("street:") && !$0.hasPrefix("conn.") }, wanted)
            }
        }
    }

    func testManifestJSONAndProblems() throws {
        let json = #"{"format":1,"name":"Test","clips":{"man.turn_left":{"file":"clips/1.m4a","duration":0.82}}}"#
        let m = try JSONDecoder().decode(VoicePackManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.clips["man.turn_left"], .init(file: "clips/1.m4a", duration: 0.82))
        XCTAssertEqual(m.problems, [])
        XCTAssertEqual(pack().problems, [])
        XCTAssertFalse(VoicePackManifest(format: 2, clips: m.clips).problems.isEmpty)
        XCTAssertFalse(VoicePackManifest(format: 1, clips: [:]).problems.isEmpty)
        for d in [0, -1, 31, Double.nan] {
            XCTAssertFalse(VoicePackManifest(format: 1, clips: ["man.merge": .init(file: "a.m4a", duration: d)]).problems.isEmpty)
        }
        // One recording for both left and right is always a mistake.
        XCTAssertFalse(VoicePackManifest(format: 1, clips: ["man.turn_left": .init(file: "a.m4a", duration: 1),
                                                          "man.turn_right": .init(file: "a.m4a", duration: 1)]).problems.isEmpty)
    }

    /// Slower clips must make the final prompt start earlier, so it still ends before the turn.
    func testRealDurationsMoveTheFinalPrompt() {
        func finalDistance(_ seconds: Double) -> Double? {
            let route = NavRoute.build(stepPolylines: [[Frame.p(0, 0), Frame.p(0, 1000)], [Frame.p(0, 1000), Frame.p(-500, 1000)], [Frame.p(-500, 1000)]],
                                       instructions: ["", "Turn left onto Massachusetts Ave", "Arrive at your destination"], expectedTravelTime: 150)
            var e = GuidanceEngine(route: route, estimator: VoicePackDurationEstimator(manifest: pack(seconds: seconds)))
            for t in 0..<95 {
                let events = e.update(LocationFix(coordinate: Frame.p(0, Double(t) * 10), course: 0, speed: 10, timestamp: Double(t)))
                for case .announce(let a) in events where a.kind == .final { return e.state.distanceToManeuver }
            }
            return nil
        }
        let quick = finalDistance(0.3), slow = finalDistance(1.5)
        XCTAssertNotNil(quick); XCTAssertNotNil(slow)
        XCTAssertGreaterThan(slow ?? 0, (quick ?? 0) + 30)
    }

    private func csv(_ name: String) throws -> [[String]] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("voice/\(name)")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("voice/\(name) isn't in the repo yet") }
        let rows = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map { Self.fields(String($0)) }
        XCTAssertEqual(rows.first, ["key", "text", "file"])
        return Array(rows.dropFirst())
    }

    /// voice/streets.csv is generated; this fails if the normalizer changes without re-exporting it.
    func testStreetsCSVMatchesTheNormalizer() throws {
        let rows = try csv("streets.csv")
        XCTAssertGreaterThan(rows.count, 1000)
        XCTAssertEqual(Set(rows.map { $0[0] }).count, rows.count, "duplicate keys")
        XCTAssertEqual(Set(rows.map { $0[2].lowercased() }).count, rows.count, "duplicate files")
        for r in rows {
            let name = String(r[0].dropFirst("street:".count))
            XCTAssertTrue(r[0].hasPrefix("street:") && !name.isEmpty)
            XCTAssertEqual(r[1], StreetNormalizer.displayCase(name))
        }
    }

    /// Route names as Apple writes them must find a clip.
    func testStreetsCSVHasRoutesAsAppleWritesThem() throws {
        let keys = Set(try csv("streets.csv").map { $0[0] })
        for s in ["I-93 N", "I-93 S", "I-90 E", "I-95 S", "US-1 N", "MA-128 N", "MA-2 W", "I-495 S", "I-64 W", "I-93", "Storrow Dr"] {
            XCTAssertTrue(keys.contains("street:" + StreetNormalizer.normalize(s)), s)
        }
    }

    /// The recording list must cover every phrase the app can say, and say the right side.
    func testPhrasesPriorityCSVCoversPhraseBank() throws {
        let rows = try csv("phrases_priority.csv")
        let text = Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1].lowercased()) })
        for t in PhraseBank.allFixedTokens {
            guard let line = text[t.key] else { XCTFail("\(t.key) is missing"); continue }
            for side in ["left", "right"] { XCTAssertEqual(line.contains(side), t.text.lowercased().contains(side), t.key) }
        }
    }

    private static func fields(_ line: String) -> [String] {
        var out = [""], quoted = false
        for c in line {
            if c == "\"" { quoted.toggle() } else if c == ",", !quoted { out.append("") } else { out[out.count - 1].append(c) }
        }
        return out
    }
}
