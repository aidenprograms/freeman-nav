import XCTest
@testable import NavCore

final class RecordingTests: XCTestCase {
    let rate = 16_000.0

    private func tone(_ seconds: Double, dBFS: Double, hz: Double = 220) -> [Float] {
        let a = pow(10, dBFS / 20) * 2.0.squareRoot()   // sine RMS = amplitude / sqrt 2
        return (0..<Int(seconds * rate)).map { Float(a * sin(2 * .pi * hz * Double($0) / rate)) }
    }
    private func noise(_ seconds: Double, dBFS: Double, seed: UInt64 = 1) -> [Float] {
        var g = SeededRNG(seed)
        let a = pow(10, dBFS / 20)
        return (0..<Int(seconds * rate)).map { _ in Float(a * g.gaussian()) }
    }
    private func plus(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map { $0 + $1 } }
    private func take(_ speech: [Float], before: Double = 0.5, after: Double = 0.5, floor: Double = -70) -> [Float] {
        let quiet = { (s: Double) in [Float](repeating: 0, count: Int(s * self.rate)) }
        let s = quiet(before) + speech + quiet(after)
        return plus(s, noise(Double(s.count) / rate, dBFS: floor))
    }
    private func rms(_ s: [Float]) -> Double { TakeAnalyzer.dB((s.reduce(0.0) { $0 + Double($1 * $1) } / Double(s.count)).squareRoot()) }

    func testRoomCheck() {
        XCTAssertEqual(TakeAnalyzer.roomCheck(noise(3, dBFS: -70), rate: rate).verdict, .quiet)
        XCTAssertEqual(TakeAnalyzer.roomCheck(noise(3, dBFS: -55), rate: rate).verdict, .acceptable)
        XCTAssertEqual(TakeAnalyzer.roomCheck(noise(3, dBFS: -40), rate: rate).verdict, .noisy)
        XCTAssertEqual(TakeAnalyzer.roomCheck(noise(3, dBFS: -40), rate: rate).noiseFloorDB, -40, accuracy: 1)
    }

    func testGoodTakeIsTrimmedAndLeveled() {
        let s = take(tone(0.8, dBFS: -26))
        let r = TakeAnalyzer.analyze(s, rate: rate, text: "turn left")
        XCTAssertEqual(r.warnings, [])
        XCTAssertEqual(Double(r.keep.lowerBound) / rate, 0.45, accuracy: 0.02)
        XCTAssertEqual(Double(r.keep.upperBound) / rate, 1.35, accuracy: 0.02)
        XCTAssertEqual(r.speechSeconds, 0.8, accuracy: 0.02)
        let out = TakeAnalyzer.process(s, r, rate: rate)
        XCTAssertEqual(rms(Array(out[Int(0.1 * rate)..<Int(0.8 * rate)])), TakeAnalyzer.targetLevelDB, accuracy: 0.5)
        XCTAssertLessThanOrEqual(TakeAnalyzer.dB(Double(out.map(abs).max()!)), TakeAnalyzer.peakCeilingDB + 0.01)
    }

    func testDifferentLevelsComeOutTheSame() {
        let levels = [-38.0, -30, -14].map { db -> Double in
            let s = take(tone(0.8, dBFS: db))
            let out = TakeAnalyzer.process(s, TakeAnalyzer.analyze(s, rate: rate, text: "merge"), rate: rate)
            return rms(Array(out[Int(0.1 * rate)..<Int(0.8 * rate)]))
        }
        for l in levels { XCTAssertEqual(l, levels[0], accuracy: 0.5) }
    }

    func testPeaksAreKeptUnderTheCeiling() {
        // A click-like peak forces less gain than the level alone would.
        var s = take(tone(0.8, dBFS: -30))
        s[Int(0.9 * rate)] = 0.9
        let out = TakeAnalyzer.process(s, TakeAnalyzer.analyze(s, rate: rate, text: "merge"), rate: rate)
        XCTAssertLessThanOrEqual(TakeAnalyzer.dB(Double(out.map(abs).max()!)), TakeAnalyzer.peakCeilingDB + 0.01)
    }

    func testWarnings() {
        func w(_ s: [Float], _ text: String = "turn left") -> [TakeWarning] { TakeAnalyzer.analyze(s, rate: rate, text: text).warnings }
        XCTAssertEqual(w(take([])), [.noSpeech])
        XCTAssertEqual(w(noise(2, dBFS: -70)), [.noSpeech])
        let clipped = take(tone(0.8, dBFS: 0).map { min(max($0 * 2, -1), 1) })
        XCTAssertTrue(w(clipped).contains(.tooLoud))
        XCTAssertEqual(w(take(tone(0.8, dBFS: -44))), [.tooQuiet])
        XCTAssertEqual(w(take(tone(0.8, dBFS: -26), before: 0.02)), [.cutOffStart])
        XCTAssertEqual(w(take(tone(0.8, dBFS: -26), after: 0.02)), [.cutOffEnd])
        XCTAssertEqual(w(take(tone(0.1, dBFS: -26)), "at the roundabout, take the fifth exit"), [.tooShort])
        XCTAssertEqual(w(take(tone(6, dBFS: -26)), "merge"), [.tooLong])
        XCTAssertEqual(w(take(tone(1.5, dBFS: -26)), "137"), [])
        // A single click isn't speech.
        var click = take([]); click[Int(0.3 * rate)] = 0.5
        XCTAssertEqual(w(click), [.noSpeech])
    }

    func testOrderPutsDirectionsFirstAndCoversEveryPhrase() {
        let order = RecordingProgress.order.map(\.key)
        XCTAssertEqual(Set(order), Set(PhraseBank.allFixedTokens.map(\.key)))
        XCTAssertEqual(order.count, 244)
        XCTAssertTrue(order.prefix(21).allSatisfy { $0.hasPrefix("man.") })
        XCTAssertEqual(order.last, "num.200")
    }

    func testSideKeysAreEveryLeftRightKeepAndExitPhrase() {
        XCTAssertEqual(Set(RecordingProgress.sideKeys), [
            "man.turn_left", "man.turn_right", "man.slight_left", "man.slight_right", "man.sharp_left", "man.sharp_right",
            "man.keep_left", "man.keep_right", "man.take_exit", "man.take_the_exit",
            "man.take_the_exit_on_the_left", "man.take_the_exit_on_the_right",
            "man.roundabout_exit_1", "man.roundabout_exit_2", "man.roundabout_exit_3", "man.roundabout_exit_4", "man.roundabout_exit_5",
            "sys.destination_on_left", "sys.destination_on_right",
        ])
    }

    func testSideCheck() {
        XCTAssertEqual(SideCheck.evaluate(expected: "turn left", heard: "Turn left."), .ok)
        XCTAssertEqual(SideCheck.evaluate(expected: "turn left", heard: "turn right"), .wrongSide(heard: "turn right"))
        XCTAssertEqual(SideCheck.evaluate(expected: "turn right", heard: "Turn left right"), .wrongSide(heard: "Turn left right"))
        XCTAssertEqual(SideCheck.evaluate(expected: "turn right", heard: "turn write"), .sideNotHeard(heard: "turn write"))
        XCTAssertEqual(SideCheck.evaluate(expected: "take exit", heard: "take exit"), .ok)
        XCTAssertEqual(SideCheck.evaluate(expected: "take exit", heard: "take exit left"), .wrongSide(heard: "take exit left"))
        XCTAssertEqual(SideCheck.evaluate(expected: "Your destination is on the right.", heard: "your destination is on the right"), .ok)
    }

    private func everythingRecorded() -> RecordingProgress {
        var p = RecordingProgress()
        for t in RecordingProgress.order { p.record(t.key, RecordedTake(id: t.key, file: "\(t.key).caf", seconds: 1, warnings: [])) }
        return p
    }

    func testPackIsBlockedUntilEverySidePhraseIsCheckedAndConfirmed() {
        var p = RecordingProgress()
        XCTAssertEqual(p.nextKey, "man.continue")
        p.record("man.continue", RecordedTake(file: "a.caf", seconds: 1, warnings: []))
        XCTAssertEqual(p.recordedCount, 1)
        XCTAssertNotEqual(p.nextKey, "man.continue")

        p = everythingRecorded()
        XCTAssertTrue(p.isComplete)
        XCTAssertEqual(p.blockers.count, 2 * RecordingProgress.sideKeys.count)
        for k in RecordingProgress.sideKeys {
            p.setSideCheck(k, takeId: k, k == "man.keep_left" ? .unavailable : .ok)
            p.confirm(k, takeId: k)
        }
        XCTAssertEqual(p.blockers, [])

        // Heard the wrong side: blocked even though the user confirmed it.
        p.setSideCheck("man.turn_left", takeId: "man.turn_left", .wrongSide(heard: "turn right"))
        XCTAssertEqual(p.blockers.count, 1)
        p.setSideCheck("man.turn_left", takeId: "man.turn_left", .sideNotHeard(heard: "turn"))
        XCTAssertEqual(p.blockers, [])

        // A new take needs a new check and a new confirmation; an old confirmation can't apply to it.
        p.record("man.turn_right", RecordedTake(id: "new", file: "b.caf", seconds: 1, warnings: []))
        XCTAssertEqual(p.blockers.count, 2)
        p.confirm("man.turn_right", takeId: "man.turn_right")
        p.setSideCheck("man.turn_right", takeId: "man.turn_right", .ok)
        XCTAssertEqual(p.blockers.count, 2)
        p.confirm("man.turn_right", takeId: "new")
        p.setSideCheck("man.turn_right", takeId: "new", .ok)
        XCTAssertEqual(p.blockers, [])
    }

    func testProgressSurvivesSaving() throws {
        var p = everythingRecorded()
        p.setSideCheck("man.turn_left", takeId: "man.turn_left", .wrongSide(heard: "turn right"))
        p.speedUp = false
        XCTAssertEqual(try JSONDecoder().decode(RecordingProgress.self, from: JSONEncoder().encode(p)), p)
    }
}
