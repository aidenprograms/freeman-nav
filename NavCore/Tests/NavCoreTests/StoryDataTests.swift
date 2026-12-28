import XCTest
@testable import NavCore

/// Checks the published story files in stories/dist: they decode, every story has sources and passed the
/// fact check, and no road story contains a word that could sound like a direction.
final class StoryDataTests: XCTestCase {
    private var dist: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../stories/dist").standardized
    }

    func testPublishedStoriesAreSafeAndSourced() throws {
        let manifestURL = dist.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { throw XCTSkip("no stories/dist") }
        let manifest = try JSONDecoder().decode(StoryManifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertGreaterThan(manifest.regions.count, 0)
        var files: [StoryRegionFile] = []
        var ids = Set<String>(), links: [(String, String)] = [], total = 0
        for region in manifest.regions {
            let file = try JSONDecoder().decode(StoryRegionFile.self,
                from: Data(contentsOf: dist.appendingPathComponent("\(region.id).json")))
            XCTAssertTrue(file.license.contains("CC BY-SA"), region.id)
            if region.id == "anywhere" {
                // His openings and arrivals: jokes, labelled as such, and never a story.
                for s in file.stories {
                    XCTAssertTrue(s.isAnywhere && s.check == "joke" && s.kind != .story && s.sources.isEmpty, s.id)
                    XCTAssertEqual(StoryText.problems(s), [], s.id)
                }
                continue
            }
            files.append(file)
            XCTAssertEqual(file.stories.count, region.stories, region.id)
            for s in file.stories {
                XCTAssertTrue(ids.insert(s.id).inserted, "duplicate id \(s.id)")
                XCTAssertEqual(StoryText.problems(s), [], s.id)
                XCTAssertEqual(s.check, "checked", s.id)
                if s.kind == .story { XCTAssertFalse(s.sources.isEmpty, s.id) }
                for link in (s.links ?? [:]).keys { links.append((s.id, link)) }
                total += 1
            }
        }
        for (from, to) in links { XCTAssertTrue(ids.contains(to), "\(from) links to missing story \(to)") }
        XCTAssertGreaterThan(total, 100)
        // The recording script the builder wrote matches what the app would export, line for line.
        let script = try String(contentsOf: dist.appendingPathComponent("story-lines.txt"), encoding: .utf8)
        XCTAssertEqual(script, StoryScript.export(files))
    }

    func testDirectionWordCheckCatchesEveryBannedWord() {
        for w in ["left", "right", "turn", "exit", "merge", "ahead", "Turning", "EXITS", "merged"] {
            XCTAssertFalse(StoryText.directionWords(in: "The river \(w) here.").isEmpty, w)
        }
        for ok in ["Leftovers stayed.", "Copyright 1912.", "The returning ships.", "Headaches."] {
            XCTAssertEqual(StoryText.directionWords(in: ok), [], ok)
        }
    }
}
