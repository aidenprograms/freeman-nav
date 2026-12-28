import XCTest
@testable import NavCore

final class StoryVoiceTests: XCTestCase {
    private func story(_ id: String = "s1", links: [String: String]? = nil) -> Story {
        Story(id: id, kind: .story, title: "T", area: "A", lat: 42, lon: -71, radius: 500, category: .water,
              long: ["One two three.", "Four five six seven."], short: ["Short one."],
              sources: [StorySource(title: "x", url: "https://example.org", license: "CC0")],
              check: "checked", review: "unreviewed", quality: 0.5, headings: nil, visible: false, months: nil,
              links: links, mode: "any")
    }

    private func pack(_ keys: [String: Double]) -> StoryClips {
        VoicePackManifest(format: 1, clips: Dictionary(uniqueKeysWithValues: keys.map { ($0.key, .init(file: $0.key + ".m4a", duration: $0.value)) })).storyClips
    }

    func testLineIDs() {
        let s = story(links: ["s0": "Back to the river."])
        let p = StoryPlayback(story: s, version: .long, fromSentence: 0, connector: "Back to the river.", linkedFrom: "s0")
        XCTAssertEqual(p.lines.map(\.id), ["story.s1.link.s0", "story.s1.long.0", "story.s1.long.1"])
        let resumed = StoryPlayback(story: s, version: .long, fromSentence: 1, connector: nil)
        XCTAssertEqual(resumed.lines.map(\.id), ["story.s1.long.1"])
    }

    func testWholeStoryUsesPackOnlyWhenEveryLineIsThere() {
        let s = story()
        let p = StoryPlayback(story: s, version: .long, fromSentence: 0, connector: nil)
        // One line missing: Apple voice for the whole story, never a mix.
        XCTAssertEqual(pack(["story.s1.long.0": 1.2]).storyVoice(for: p), .apple)
        let full = pack(["story.s1.long.0": 1.2, "story.s1.long.1": 1.5])
        guard case .pack(let clips, _) = full.storyVoice(for: p) else { return XCTFail("expected the pack") }
        XCTAssertEqual(clips.map(\.duration), [1.2, 1.5])
        // The short version isn't in the pack, so it's spoken by Apple's voice.
        XCTAssertEqual(full.storyVoice(for: StoryPlayback(story: s, version: .short, fromSentence: 0, connector: nil)), .apple)
        // A resumed story keeps the pack voice: the check is on the whole version, not the rest.
        guard case .pack(let rest, _) = full.storyVoice(for: StoryPlayback(story: s, version: .long, fromSentence: 1, connector: nil)) else { return XCTFail() }
        XCTAssertEqual(rest.map(\.duration), [1.5])
    }

    func testMissingLinkClipSkipsTheLinkInsteadOfMixingVoices() {
        let s = story(links: ["s0": "Back to the river."])
        let p = StoryPlayback(story: s, version: .long, fromSentence: 0, connector: "Back to the river.", linkedFrom: "s0")
        let full = pack(["story.s1.long.0": 1.2, "story.s1.long.1": 1.5])
        guard case .pack(let clips, let skipLink) = full.storyVoice(for: p) else { return XCTFail() }
        XCTAssertTrue(skipLink)
        XCTAssertEqual(clips.count, 2)
        let d = RecordedStoryDurations(clips: full)
        XCTAssertEqual(d.linkDuration(s, from: "s0", text: "Back to the river."), 0)
        let withLink = pack(["story.s1.long.0": 1.2, "story.s1.long.1": 1.5, "story.s1.link.s0": 0.9])
        guard case .pack(let c2, let skip2) = withLink.storyVoice(for: p) else { return XCTFail() }
        XCTAssertFalse(skip2)
        XCTAssertEqual(c2.map(\.duration), [0.9, 1.2, 1.5])
    }

    func testDurationsUseRealClipLengthsOrTheEstimate() {
        let s = story()
        let full = pack(["story.s1.long.0": 1.2, "story.s1.long.1": 1.5])
        let d = RecordedStoryDurations(clips: full)
        XCTAssertEqual(d.durations(s, .long), [1.2 + StoryClips.pause, 1.5 + StoryClips.pause])
        XCTAssertEqual(d.durations(s, .short), EstimatedStoryDurations().durations(s, .short))
        let measured = RecordedStoryDurations(clips: full, fallback: EstimatedStoryDurations(secondsPerWord: 0.5))
        XCTAssertEqual(measured.durations(s, .short), EstimatedStoryDurations(secondsPerWord: 0.5).durations(s, .short))
    }

    func testSpeechRateMeterLearnsAndIgnoresNonsense() {
        var m = SpeechRateMeter()
        XCTAssertEqual(m.secondsPerWord, 0.36, accuracy: 1e-9)
        for _ in 0..<30 { m.record(words: 10, seconds: 4.5 + 0.3 + 0.35) }     // 0.45 s a word on this phone
        XCTAssertEqual(m.secondsPerWord, 0.45, accuracy: 0.01)
        let before = m.secondsPerWord
        m.record(words: 10, seconds: 60)      // interrupted by a call: ignored
        m.record(words: 0, seconds: 2)
        m.record(words: 10, seconds: 0.1)
        XCTAssertEqual(m.secondsPerWord, before, accuracy: 1e-9)
        // Never trusts a measured rate faster than the estimate's floor or slower than its ceiling.
        for _ in 0..<200 { m.record(words: 10, seconds: 10 * 0.62 + 0.65) }
        XCTAssertLessThanOrEqual(m.secondsPerWord, 0.6)
    }

    func testScriptExportListsEveryLineWithItsID() {
        let s = story(links: ["s0": "Back to the river."])
        let file = StoryRegionFile(v: 1, region: "r", built: "x", bbox: [0, 0, 1, 1], license: "CC BY-SA 4.0", stories: [s])
        let text = StoryScript.export([file])
        XCTAssertEqual(text.split(separator: "\n").map(String.init), [
            "# id\ttext",
            "story.s1.link.s0\tBack to the river.",
            "story.s1.long.0\tOne two three.",
            "story.s1.long.1\tFour five six seven.",
            "story.s1.short.0\tShort one.",
        ])
    }

    func testSentencesSplitTypedText() {
        XCTAssertEqual(StoryText.sentences("Grandpa farmed here. He grew corn!\nAnd beans?  Mostly 3.5 acres"),
                       ["Grandpa farmed here.", "He grew corn!", "And beans?", "Mostly 3.5 acres"])
        XCTAssertEqual(StoryText.sentences("   "), [])
    }

    // MARK: The Deceased's own recordings

    func testFingerprintMatchesTheRecordingTool() {
        XCTAssertEqual(SHA256.hex([]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(StoryClips.key(" One two “three”. "), "58f288bfc76452af")
    }

    func testAChangedLineNeverPlaysAnOldRecording() {
        var s = story()
        let clips = StoryClips(byText: Dictionary(uniqueKeysWithValues: s.long.map { (StoryClips.key($0), .init(file: "x.m4a", duration: 2)) }))
        XCTAssertTrue(clips.hasStory(s, .long))
        s.long[1] = "Four five six eight."
        XCTAssertFalse(clips.hasStory(s, .long))
    }

    func testTheJokeComesLastAndIsLeftOutWithoutItsClip() {
        var s = story()
        s.joke = "I can relate."
        XCTAssertEqual(s.lines(.long).map(\.id), ["story.s1.long.0", "story.s1.long.1", "story.s1.joke"])
        XCTAssertEqual(s.sentences(.short), ["Short one."])
        let facts = pack(["story.s1.long.0": 1, "story.s1.long.1": 1])
        guard case .pack(let c, _) = facts.storyVoice(for: StoryPlayback(story: s, version: .long, fromSentence: 0, connector: nil)) else { return XCTFail() }
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(RecordedStoryDurations(clips: facts).durations(s, .long).last, 0)
        let all = pack(["story.s1.long.0": 1, "story.s1.long.1": 1, "story.s1.joke": 1])
        XCTAssertEqual(RecordedStoryDurations(clips: all).durations(s, .long), [1 + StoryClips.pause, 1 + StoryClips.pause, 1 + StoryClips.beforeJoke])
        s.joke = "Turn left, son."
        XCTAssertFalse(StoryText.problems(s).isEmpty)
    }

    func testOnlyCheckedClipsAreUsed() {
        let a = "0123456789abcdef", b = "fedcba9876543210"
        let ix = StoryClipIndex(v: 1, voice: StoryClips.voice, region: "r", clips: [a: 2, b: 2, "../../evil": 2], ready: [a, "../../evil"])
        XCTAssertEqual(ix.usable(folder: "r"), [a: .init(file: "r/\(a).m4a", duration: 2)])
        XCTAssertTrue(StoryClipIndex(v: 1, voice: "someone", region: "r", clips: [a: 2], ready: [a]).usable(folder: "r").isEmpty)
    }

    func testGreetingsRotate() {
        func line(_ id: String, _ lat: Double = 0) -> Story {
            Story(id: id, kind: .opening, title: "", lat: lat, lon: -71, radius: 5000, category: .places, long: ["Hi."], short: ["Hi."])
        }
        let all = [line("any-opening-0"), line("any-opening-1"), line("here", 42), line("elsewhere", 45)], c = Coordinate(lat: 42, lon: -71)
        var m = StoryMemory(), got: [String] = []
        for i in 1...4 { let g = StoryRules.greeting(.opening, all, at: c, memory: m)!; got.append(g.id); m.markHeard(g.id, at: Double(i)) }
        XCTAssertEqual(got, ["here", "any-opening-0", "any-opening-1", "here"])
    }
}
