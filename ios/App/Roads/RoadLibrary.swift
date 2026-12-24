import CryptoKit
import Foundation
import NavCore

/// The road files on this phone: a highways file for every state (fetched on first launch, Wi-Fi only
/// unless allowed), optional state packs, and the roads.sqlite that app 1.0.3 and older downloaded.
@MainActor
@Observable
final class RoadLibrary {
    private(set) var source: LayeredRoadSource?
    private(set) var installed: [RoadIndex.File] = []
    /// Build date of the older roads.sqlite. It keeps working until the user removes it.
    private(set) var originalBuiltAt: String?
    private(set) var available: RoadIndex?
    /// Fraction done by file id, for downloads under way.
    private(set) var progress: [String: Double] = [:]
    private(set) var message: String?

    var base: RoadIndex.File? { installed.first(where: \.isBase) }
    var statePacks: [RoadIndex.File] { available?.files.filter { !$0.isBase } ?? installed.filter { !$0.isBase } }
    var updates: [RoadIndex.File] { available?.updates(for: installed) ?? [] }
    func isInstalled(_ f: RoadIndex.File) -> Bool { installed.contains { $0.id == f.id } }

    static var allowsCellular: Bool { UserDefaults.standard.bool(forKey: "roadsOverCellular") }

    private let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private var folder: URL { support.appendingPathComponent("roads", isDirectory: true) }
    private var listURL: URL { folder.appendingPathComponent("installed.json") }
    private var originalURL: URL { support.appendingPathComponent("roads.sqlite") }

    func load() {
        if let data = try? Data(contentsOf: listURL), let list = try? JSONDecoder().decode([RoadIndex.File].self, from: data) {
            installed = list
        }
        openFiles()
    }

    private func openFiles() {
        var states: [any RoadSource] = [], highways: (any RoadSource)?
        installed = installed.filter { f in
            do {
                let file = try CompactRoadFile(url: folder.appendingPathComponent(f.file))
                if f.isBase { highways = file } else { states.append(file) }
                return true
            } catch {
                message = "\(f.name): \(error.localizedDescription)"
                DebugLog.shared.write("road file \(f.file): \(error.localizedDescription)")
                return false
            }
        }
        originalBuiltAt = nil
        if FileManager.default.fileExists(atPath: originalURL.path), let original = try? OriginalRoadFile(url: originalURL) {
            states.append(original)
            originalBuiltAt = original.meta["built_at"] ?? ""
        }
        source = states.isEmpty && highways == nil ? nil : LayeredRoadSource(detailed: states, highways: highways)
    }

    // MARK: downloads

    /// The same failure for the same file within two minutes is one try (taps and retries in a row): log it once.
    @ObservationIgnored private var lastFailure: [String: (line: String, at: Date)] = [:]
    private func logOnce(_ key: String, _ line: String) {
        if let last = lastFailure[key], last.line == line, Date().timeIntervalSince(last.at) < 120 { return }
        lastFailure[key] = (line, Date())
        DebugLog.shared.write(line)
    }

    func refresh() async {
        do {
            guard let base = BuildConfig.roadPacksURL else { throw RoadDBError.notConfigured }
            let request = URLRequest(url: base.appendingPathComponent("roads-index.json"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            guard let index = try? JSONDecoder().decode(RoadIndex.self, from: data), index.isValid else { throw RoadDBError.badIndex }
            available = index
        } catch {
            message = "Couldn't check for road data: \(error.localizedDescription)"
            logOnce("road index", "road index failed: \(error.localizedDescription)")
        }
    }

    func downloadBase() async {
        if available == nil { await refresh() }
        if let file = available?.files.first(where: \.isBase) { await download(file) }
    }

    func updateAll() async {
        for f in updates { await download(f) }
    }

    func download(_ file: RoadIndex.File) async {
        guard progress[file.id] == nil, let url = BuildConfig.roadPacksURL?.appendingPathComponent(file.file) else { return }
        progress[file.id] = 0
        message = nil
        defer { progress[file.id] = nil }
        do {
            let tmp = try await RoadDownload.fetch(url, allowsCellular: Self.allowsCellular) { [weak self] done in
                Task { @MainActor [weak self] in if self?.progress[file.id] != nil { self?.progress[file.id] = done } }
            }
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await Task.detached(priority: .utility) {
                guard try RoadDownload.sha256(tmp) == file.sha256 else { throw RoadDBError.damaged }
                _ = try CompactRoadFile(url: tmp)
            }.value
            try install(file, from: tmp)
        } catch {
            message = "\(file.name): \(error.localizedDescription)"
            logOnce(file.file, "road download \(file.file) failed: \(error.localizedDescription)")
        }
    }

    private func install(_ file: RoadIndex.File, from tmp: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dir = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        let target = folder.appendingPathComponent(file.file)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tmp, to: target)
        try save(installed.filter { $0.id != file.id } + [file])
    }

    func remove(_ file: RoadIndex.File) {
        do { try save(installed.filter { $0.id != file.id }) } catch { message = error.localizedDescription }
    }

    func removeOriginal() {
        try? FileManager.default.removeItem(at: originalURL)
        openFiles()
    }

    /// Writes the list first, then deletes files that aren't on it. A trip under way keeps its open files.
    private func save(_ list: [RoadIndex.File]) throws {
        try JSONEncoder().encode(list).write(to: listURL, options: .atomic)
        installed = list
        openFiles()
        let keep = Set(list.map(\.file) + [listURL.lastPathComponent])
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

enum RoadDownload {
    /// Downloads to a temporary file the caller owns, picking up where it left off if the connection drops.
    static func fetch(_ url: URL, allowsCellular: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = allowsCellular
        config.timeoutIntervalForResource = 60 * 60
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var resume: Data?
        for attempt in 1... {
            do { return try await run(session, url, resume, progress) } catch {
                resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                guard resume != nil, attempt < 5 else { throw error }
                try await Task.sleep(for: .seconds(2))
            }
        }
        throw URLError(.unknown)
    }

    private static func run(_ session: URLSession, _ url: URL, _ resume: Data?, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var watch: NSKeyValueObservation?
        defer { watch?.invalidate() }
        return try await withCheckedThrowingContinuation { done in
            let finish: @Sendable (URL?, URLResponse?, Error?) -> Void = { tmp, response, error in
                if let error { return done.resume(throwing: error) }
                // 206 when a dropped download was continued.
                guard let tmp, let status = (response as? HTTPURLResponse)?.statusCode, status == 200 || status == 206 else {
                    return done.resume(throwing: URLError(.badServerResponse))
                }
                // The system deletes its file when this handler returns.
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
                done.resume(with: Result { try FileManager.default.moveItem(at: tmp, to: kept); return kept })
            }
            let task = resume.map { session.downloadTask(withResumeData: $0, completionHandler: finish) }
                ?? session.downloadTask(with: url, completionHandler: finish)
            watch = task.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
            task.resume()
        }
    }

    static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
