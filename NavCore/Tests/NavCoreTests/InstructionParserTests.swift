import XCTest
@testable import NavCore

final class InstructionParserTests: XCTestCase {

    func k(_ s: String, angle: Double? = nil) -> Maneuver { InstructionParser.parse(s, turnAngle: angle).maneuver }

    func testTurns() {
        XCTAssertEqual(k("Turn right onto Main St").kind, .turnRight)
        XCTAssertEqual(k("Turn right onto Main St").street, "Main St")
        XCTAssertEqual(k("Turn left onto Massachusetts Ave").kind, .turnLeft)
        XCTAssertEqual(k("Turn left onto Massachusetts Ave").street, "Massachusetts Ave")
        XCTAssertEqual(k("Turn left to stay on Broadway").street, "Broadway")
        XCTAssertEqual(k("Sharp right onto Prospect St").kind, .sharpRight)
        XCTAssertEqual(k("Slight left onto Concord Ave").kind, .slightLeft)
        XCTAssertEqual(k("Bear right onto Fresh Pond Pkwy").kind, .slightRight)
        XCTAssertEqual(k("Make a U-turn").kind, .uTurn)
        XCTAssertEqual(k("Make a U turn at Oak St").kind, .uTurn)
    }

    /// Apple's walking wording, from real Boston walking routes (2026-12-23).
    func testWalkingWording() {
        XCTAssertEqual(k("Take a left").kind, .turnLeft)
        XCTAssertEqual(k("Take a right onto Boylston St").kind, .turnRight)
        XCTAssertEqual(k("Take a right onto Boylston St").street, "Boylston St")
        XCTAssertEqual(k("Take a left onto Jersey St").street, "Jersey St")
        XCTAssertEqual(k("Take a slight right turn").kind, .slightRight)
        XCTAssertEqual(k("Take a slight left turn").kind, .slightLeft)
        XCTAssertEqual(k("Take a sharp left").kind, .sharpLeft)
        XCTAssertEqual(k("Walk over the bridge, Boylston St").kind, .continueStraight)
        XCTAssertEqual(k("Proceed to the route").kind, .continueStraight)
        XCTAssertFalse(InstructionParser.parse("Take a left", turnAngle: -80).usedAngleFallback)
    }

    func testKeepExitMerge() {
        XCTAssertEqual(k("Keep left at the fork").kind, .keepLeft)
        XCTAssertEqual(k("Keep right to stay on I-93 N").kind, .keepRight)
        XCTAssertEqual(k("Keep right to stay on I-93 N").street, "I-93 N")
        let e = k("Take exit 26 toward Storrow Dr")
        XCTAssertEqual(e.kind, .exit); XCTAssertEqual(e.exitNumber, "26"); XCTAssertEqual(e.toward, "Storrow Dr")
        XCTAssertEqual(k("Take exit 12A onto MA-2 W").exitNumber, "12A")
        XCTAssertEqual(k("Take exit 12 A toward Arlington").exitNumber, "12A")
        XCTAssertEqual(k("Take the exit on the left toward Cambridge").kind, .exitLeft)
        XCTAssertEqual(k("Take the ramp onto I-90 W").kind, .exit)
        XCTAssertEqual(k("Take the ramp onto I-90 W").street, "I-90 W")
        XCTAssertEqual(k("Merge onto I-90 W").kind, .merge)
        XCTAssertEqual(k("Merge onto I-90 W").street, "I-90 W")
    }

    func testRoundabout() {
        let r = k("At the roundabout, take the 2nd exit onto Concord Ave")
        XCTAssertEqual(r.kind, .roundabout); XCTAssertEqual(r.roundaboutExit, 2); XCTAssertEqual(r.street, "Concord Ave")
        XCTAssertEqual(k("At the rotary, take the third exit").roundaboutExit, 3)
    }

    func testDepartContinueArrive() {
        XCTAssertEqual(InstructionParser.parse("", isFirst: true).maneuver.kind, .depart)
        XCTAssertEqual(k("Head north on Main St").kind, .depart)
        XCTAssertEqual(k("Head north on Main St").street, "Main St")
        XCTAssertEqual(k("Continue onto Memorial Dr").kind, .continueStraight)
        XCTAssertEqual(k("Continue onto Memorial Dr").street, "Memorial Dr")
        let a = k("The destination is on your left")
        XCTAssertEqual(a.kind, .arrive); XCTAssertEqual(a.arrivalSide, .left)
        XCTAssertEqual(k("The destination is on the right").arrivalSide, .right)
        XCTAssertEqual(k("Arrive at the destination").kind, .arrive)
        XCTAssertNil(k("The destination is on your left").street)
    }

    func testGeometryOverridesWrongSide() {
        let r = InstructionParser.parse("Turn left onto Elm St", turnAngle: 88)
        XCTAssertEqual(r.maneuver.kind, .turnRight)
        XCTAssertTrue(r.sideDisagreement)
        // Small angles (keeps, slight bends) never flip.
        let keep = InstructionParser.parse("Keep left at the fork", turnAngle: 12)
        XCTAssertEqual(keep.maneuver.kind, .keepLeft)
        XCTAssertFalse(keep.sideDisagreement)
        // Matching side: no flag.
        XCTAssertFalse(InstructionParser.parse("Turn right onto Elm St", turnAngle: 90).sideDisagreement)
    }

    func testUnknownFallsBackToAngle() {
        let r = InstructionParser.parse("Proceed to the thing", turnAngle: -95)
        // "Proceed" reads as continue; geometry says left: kind keeps text reading (no side), so check pure fallback:
        XCTAssertEqual(r.maneuver.kind, .continueStraight)
        let u = InstructionParser.parse("Gibberish instruction", turnAngle: -95)
        XCTAssertEqual(u.maneuver.kind, .turnLeft); XCTAssertTrue(u.usedAngleFallback)
        XCTAssertEqual(InstructionParser.kindFromAngle(10), .continueStraight)
        XCTAssertEqual(InstructionParser.kindFromAngle(30), .slightRight)
        XCTAssertEqual(InstructionParser.kindFromAngle(-150), .sharpLeft)
        XCTAssertEqual(InstructionParser.kindFromAngle(175), .uTurn)
    }

    func testNoParsedManeuverEverHasWrongSideWord() {
        // Every left/right sentence must parse to a kind on the same side (no geometry).
        for (s, side) in [("Turn left onto A St", Side.left), ("Turn right onto A St", .right), ("Sharp left onto A St", .left),
                          ("Sharp right onto A St", .right), ("Slight left onto A St", .left), ("Slight right onto A St", .right),
                          ("Keep left", .left), ("Keep right", .right), ("Bear left onto A St", .left), ("Bear right onto A St", .right)] {
            XCTAssertEqual(k(s).kind.side, side, s)
        }
    }
}

final class StreetNormalizerTests: XCTestCase {
    func n(_ s: String) -> String { StreetNormalizer.normalize(s) }

    func testSuffixes() {
        XCTAssertEqual(n("Massachusetts Ave"), "massachusetts avenue")
        XCTAssertEqual(n("Massachusetts Avenue"), "massachusetts avenue")
        XCTAssertEqual(n("Fresh Pond Pkwy"), "fresh pond parkway")
        XCTAssertEqual(n("Main St"), "main street")
        XCTAssertEqual(n("St Paul St"), "saint paul street")
        XCTAssertEqual(n("N Harvard St"), "north harvard street")
        XCTAssertEqual(n("Memorial Dr."), "memorial drive")
        XCTAssertEqual(n("Mt Auburn St"), "mount auburn street")
    }

    func testRefs() {
        XCTAssertEqual(n("I-93 N"), "interstate 93 north")
        XCTAssertEqual(n("I 90"), "interstate 90")
        XCTAssertEqual(n("US-1"), "u.s. 1")
        XCTAssertEqual(n("US 45 S"), "u.s. 45 south")
        XCTAssertEqual(n("MA-2 W"), "route 2 west")
        XCTAssertEqual(n("Route 2"), "route 2")
        XCTAssertEqual(n("IL-1"), "route 1")
        XCTAssertEqual(n("I-93;US-1"), "interstate 93")
    }

    func testDisplayCase() {
        XCTAssertEqual(StreetNormalizer.displayCase("massachusetts avenue"), "Massachusetts Avenue")
        XCTAssertEqual(StreetNormalizer.displayCase("u.s. 45 south"), "U.S. 45 South")
    }
}

final class PhraseTests: XCTestCase {
    func testUtteranceText() {
        let m = Maneuver(kind: .turnRight, street: "Elm St")
        let u = PhraseComposer.utterance(distance: .quarterMile, maneuver: m)
        XCTAssertEqual(u.text, "In a quarter mile, turn right onto Elm Street.")
        XCTAssertEqual(u.tokens.map(\.key), ["dist.quarterMile", "man.turn_right", "conn.onto", "street:elm street"])
    }

    func testExitTokens() {
        let m = Maneuver(kind: .exit, toward: "Storrow Dr", exitNumber: "12A")
        let u = PhraseComposer.utterance(distance: nil, maneuver: m)
        XCTAssertEqual(u.tokens.map(\.key), ["man.take_exit", "num.12", "letter.A", "conn.toward", "street:storrow drive"])
        XCTAssertEqual(u.text, "Take exit 12A toward Storrow Drive.")
    }

    func testChained() {
        let u = PhraseComposer.utterance(distance: .ft500, maneuver: Maneuver(kind: .turnRight, street: "Elm St"),
                                         then: Maneuver(kind: .turnLeft, street: "Oak Ave"))
        XCTAssertEqual(u.text, "In 500 feet, turn right onto Elm Street, then turn left.")
    }

    func testArrival() {
        XCTAssertEqual(PhraseComposer.utterance(distance: .ft300, maneuver: Maneuver(kind: .arrive, arrivalSide: .left)).text,
                       "Your destination is on the left.")
    }

    func testEveryKindProducesKnownFixedTokens() {
        let fixed = Set(PhraseBank.allFixedTokens.map(\.key))
        for kind in ManeuverKind.allCases where kind != .depart && kind != .unknown {
            for m in [Maneuver(kind: kind, street: "Elm St", exitNumber: "26", roundaboutExit: 2, arrivalSide: .right),
                      Maneuver(kind: kind)] {
                for t in PhraseComposer.utterance(distance: .quarterMile, maneuver: m, then: Maneuver(kind: .turnLeft)).tokens {
                    if case .street = t { continue }
                    XCTAssertTrue(fixed.contains(t.key), "\(kind): \(t.key) missing from PhraseBank")
                }
            }
        }
    }
}
