import CryptoKit
import Foundation
import NavCore
import Observation
import ZIPFoundation

/// The Deceased's own recordings of the stories: one file per region from the repo's `story-voices` release,
/// downloaded on Wi-Fi when a region is needed and kept on the phone. Only The Deceased uses them.
@MainActor
@Observable
final class StoryVoiceStore {
    private(set) var clips: [String: VoicePackManifest.Clip] = [:]
    /// Installed regions and the fingerprint of the file each came from.
    private(set) var installed: [String: Installed] = [:]
    private(set) var isDownloading = false
    /// Regions a trip needed that aren't here yet; fetched the next time there's Wi-Fi.
    private(set) var wanted: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "storyVoicesWanted") ?? []) {
        didSet { UserDefaults.standard.set(wanted.sorted(), forKey: "storyVoicesWanted") }
    }
    struct Installed: Codable, Equatable { var sha256: String; var bytes: Int; var used: Date? }
    /// The least recently needed regions make room past this.
    private static let limit = 600_000_000

    @ObservationIgnored private var list: StoryVoiceList?
    @ObservationIgnored private var listDate = Date.distantPast
    @ObservationIgnored private var worker: Task<Void, Never>?

    static let folder: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("StoryVoices", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()
    private static var base: URL? {
        BuildConfig.gitHubRepo.flatMap { URL(string: "https://github.com/\($0)/releases/download/story-voices/") }
    }
    /// Wi-Fi only: never on cellular, a hotspot or in Low Data Mode.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.allowsExpensiveNetworkAccess = false
        c.allowsConstrainedNetworkAccess = false
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    var bytes: Int { installed.values.reduce(0) { $0 + $1.bytes } }

    init() {
        installed = (try? Data(contentsOf: Self.folder.appendingPathComponent("installed.json")))
            .flatMap { try? JSONDecoder().decode([String: Installed].self, from: $0) } ?? [:]
        for r in installed.keys {
            guard let c = Self.read(r) else { installed[r] = nil; continue }
            clips.merge(c) { a, _ in a }
        }
    }

    private nonisolated static func read(_ region: String) -> [String: VoicePackManifest.Clip]? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(region).appendingPathComponent("index.json")),
              let ix = try? JSONDecoder().decode(StoryClipIndex.self, from: d) else { return nil }
        return ix.usable(folder: region)
    }

    /// Asks for these regions' recordings, now if there's Wi-Fi, otherwise the next time there is.
    func want(_ regions: [String]) {
        wanted.formUnion(regions)
        for r in regions where installed[r] != nil { installed[r]?.used = Date() }
        guard worker == nil, !wanted.isEmpty, Self.base != nil else { return }
        worker = Task { [weak self] in await self?.run(); self?.worker = nil; self?.isDownloading = false }
    }

    /// At launch: finish what's waiting, and bring installed regions up to date.
    func refresh() {
        let dates = installed
        want(Array(installed.keys) + ["anywhere"])
        for (k, v) in dates { installed[k]?.used = v.used }   // checking for updates isn't using
    }

    func removeAll() {
        worker?.cancel(); worker = nil
        wanted = []; installed = [:]; clips = [:]
        for f in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
    }

    private func run() async {
        guard let base = Self.base else { return }
        if list == nil || Date().timeIntervalSince(listDate) > 6 * 3600 {
            var req = URLRequest(url: base.appendingPathComponent("voices.json"))
            req.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (d, r) = try? await Self.session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
                  let l = try? JSONDecoder().decode(StoryVoiceList.self, from: d), l.v == 1, l.voice == StoryClips.voice else { return }
            list = l; listDate = Date()
        }
        guard let list else { return }
        while !Task.isCancelled, let id = wanted.sorted().first {
            guard let r = list.regions.first(where: { $0.id == id }), installed[id]?.sha256 != r.sha256 else { wanted.remove(id); continue }
            isDownloading = true
            guard let (tmp, resp) = try? await Self.session.download(from: base.appendingPathComponent(r.file)),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return }   // still wanted: tried again on the next Wi-Fi
            let ok = await Task.detached(priority: .utility) { Self.install(tmp, r) }.value
            if Task.isCancelled { return }
            wanted.remove(id)
            guard ok else { DebugLog.shared.write("story voice \(id): the file didn't check out"); continue }
            installed[id] = Installed(sha256: r.sha256, bytes: r.bytes, used: Date())
            while bytes > Self.limit, let old = installed.filter({ $0.key != id && $0.key != "anywhere" }).min(by: { ($0.value.used ?? .distantPast) < ($1.value.used ?? .distantPast) })?.key {
                installed[old] = nil
                try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(old))
            }
            if let d = try? JSONEncoder().encode(installed) { try? d.write(to: Self.folder.appendingPathComponent("installed.json"), options: .atomic) }
            clips = installed.keys.compactMap(Self.read).reduce(into: [:]) { $0.merge($1) { a, _ in a } }
            DebugLog.shared.write("story voice \(id): \(r.clips) clips ready")
        }
    }

    /// Checks the whole file's fingerprint, then unpacks only clips named by the index, under our own names.
    private nonisolated static func install(_ tmp: URL, _ r: StoryVoiceList.Region) -> Bool {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tmp) }
        guard r.id.range(of: #"^[a-z0-9._-]{1,60}$"#, options: .regularExpression) != nil, !r.id.hasPrefix("."), r.bytes < 200_000_000,
              let data = try? Data(contentsOf: tmp, options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == r.sha256,
              let zip = try? Archive(data: data, accessMode: .read), let entry = zip["index.json"] else { return false }
        var raw = Data()
        guard (try? zip.extract(entry, consumer: { raw.append($0) })) != nil, let ix = try? JSONDecoder().decode(StoryClipIndex.self, from: raw), ix.region == r.id else { return false }
        let staging = folder.appendingPathComponent(".new-\(r.id)", isDirectory: true), dst = folder.appendingPathComponent(r.id, isDirectory: true)
        try? fm.removeItem(at: staging)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for key in ix.usable(folder: "x").keys {
                guard let e = zip["\(key).m4a"], e.type == .file, e.uncompressedSize < 5_000_000 else { return false }
                _ = try zip.extract(e, to: staging.appendingPathComponent("\(key).m4a"))
            }
            try raw.write(to: staging.appendingPathComponent("index.json"))
            if fm.fileExists(atPath: dst.path) { _ = try fm.replaceItemAt(dst, withItemAt: staging) } else { try fm.moveItem(at: staging, to: dst) }
            return true
        } catch { return false }
    }
}
