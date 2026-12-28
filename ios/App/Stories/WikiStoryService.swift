import CoreLocation
import Foundation
import NavCore
import Observation

/// Stories from Wikipedia for places our own stories don't cover. Asks about whole squares of the map (about 7 miles
/// tall), never the phone's position; one request at a time; every answer is kept on the phone for 60 days.
@MainActor
@Observable
final class WikiStoryService {
    enum State: Equatable { case idle, loading, offline }
    private(set) var state = State.idle
    /// Set in Settings. Off: nothing is sent to Wikipedia, and saved Wikipedia stories aren't used.
    var isOn: Bool = UserDefaults.standard.object(forKey: "wikipediaStories") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "wikipediaStories")
            if !isOn { queue = []; worker?.cancel(); worker = nil; state = .idle }
        }
    }
    /// Stories loaded since the app started, by id.
    private(set) var known: [String: Story] = [:]

    @ObservationIgnored var onStories: (([Story]) -> Void)?
    /// Wikipedia articles our own stories already tell.
    @ObservationIgnored var covered: Set<String> = []
    /// Squares the downloaded library already covers: nothing is asked about them.
    @ObservationIgnored var inLibrary: ((WikiCell) -> Bool)?
    @ObservationIgnored private var queue: [WikiCell] = []
    @ObservationIgnored private var done: Set<WikiCell> = []
    @ObservationIgnored private var worker: Task<Void, Never>?

    private static let keep = 60 * 86400.0, maxFiles = 600
    private static let folder: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Stories/wikipedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    /// The squares wanted now, most urgent first. Replaces what was waiting.
    func want(_ cells: [WikiCell]) {
        guard isOn else { return }
        queue = cells.filter { !done.contains($0) && !(inLibrary?($0) ?? false) }
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in await self?.run(); self?.worker = nil }
    }

    /// Loads the squares around one spot and waits for them ("Tell me one now").
    func load(around c: Coordinate) async {
        guard isOn else { return }
        for cell in WikiCell.ahead(of: c, course: nil, reach: 0) where !done.contains(cell) && !(inLibrary?(cell) ?? false) { _ = await load(cell) }
    }

    private func run() async {
        while !Task.isCancelled, isOn, let cell = queue.first {
            if await load(cell) {
                queue.removeAll { $0 == cell }
            } else {
                // Saved squares farther along may still be on the phone.
                if let saved = queue.first(where: { Self.isSaved($0) }) { _ = await load(saved); queue.removeAll { $0 == saved } }
                else { try? await Task.sleep(for: .seconds(20)) }
            }
        }
        if state == .loading { state = .idle }
    }

    private static func file(_ c: WikiCell) -> URL { folder.appendingPathComponent(c.key + ".json") }
    private static func isSaved(_ c: WikiCell) -> Bool { FileManager.default.fileExists(atPath: file(c).path) }

    /// true when the square's stories are ready (from the phone or from Wikipedia).
    private func load(_ cell: WikiCell) async -> Bool {
        let file = Self.file(cell), covered = covered
        let saved = await Task.detached(priority: .utility) { () -> (stories: [Story], old: Bool)? in
            guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode([Story].self, from: d) else { return nil }
            let date = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
            return (s, Date().timeIntervalSince(date) > Self.keep)
        }.value
        if let saved, !saved.old { accept(saved.stories, cell); return true }
        state = .loading
        do {
            let fresh = try await Task.detached(priority: .utility) {
                let s = try await WikiCollector.stories(in: cell, skipping: covered) { url in
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(100))
                    return try await TransitClient.shared.get(url).0
                }
                try? JSONEncoder().encode(s).write(to: file, options: .atomic)
                Self.prune()
                return s
            }.value
            guard isOn else { return false }
            state = .idle
            accept(fresh, cell)
            DebugLog.shared.write("stories: \(fresh.count) from Wikipedia for square \(cell.key)")
            return true
        } catch {
            state = .offline
            if let saved { accept(saved.stories, cell); return true }   // old is better than silence
            return false
        }
    }

    private func accept(_ list: [Story], _ cell: WikiCell) {
        done.insert(cell)
        let fit = list.filter { !covered.contains($0.title) && StoryText.problems($0).isEmpty }
        for s in fit { known[s.id] = s }
        if !fit.isEmpty { onStories?(fit) }
    }

    nonisolated private static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), files.count > maxFiles else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (f, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - maxFiles) { try? fm.removeItem(at: f) }
    }
}
