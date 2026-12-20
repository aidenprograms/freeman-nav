import AVFoundation
import Foundation
import NavCore
import ZIPFoundation

/// Checks a voicepack.zip and unpacks it. Nothing replaces the current pack until every clip has passed.
/// Format: voice/VOICEPACK_FORMAT.md.
enum VoicePackInstaller {
    enum Failure: LocalizedError {
        case notAPack, invalid([String])
        var errorDescription: String? {
            switch self {
            case .notAPack: return "This isn't a voice pack: it has no readable manifest.json."
            case .invalid(let problems):
                let more = problems.count > 3 ? " (and \(problems.count - 3) more problems)" : ""
                return "The voice pack can't be used. " + problems.prefix(3).joined(separator: " ") + more
            }
        }
    }

    /// Real length may differ this much from the manifest (encoders pad clips slightly).
    static let durationTolerance = 0.25

    /// Installs into `folder`, replacing any pack there, and returns its manifest. Slow; call off the main thread.
    static func install(zip: URL, into folder: URL) throws -> VoicePackManifest {
        let fm = FileManager.default
        guard let archive = try? Archive(url: zip, accessMode: .read), let entry = archive["manifest.json"] else { throw Failure.notAPack }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        guard var manifest = try? JSONDecoder().decode(VoicePackManifest.self, from: data) else { throw Failure.notAPack }
        guard manifest.problems.isEmpty else { throw Failure.invalid(manifest.problems) }

        let staging = folder.deletingLastPathComponent().appendingPathComponent("VoicePack-importing", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var problems: [String] = []
        for (i, key) in manifest.clips.keys.sorted().enumerated() {
            guard let clip = manifest.clips[key] else { continue }
            guard let file = archive[clip.file], file.type == .file else { problems.append("\(key): \(clip.file) is missing."); continue }
            // Our own file names, so a path inside the zip can never write outside the folder.
            let name = "\(i)." + ((clip.file as NSString).pathExtension.lowercased())
            let url = staging.appendingPathComponent(name)
            do {
                _ = try archive.extract(file, to: url)
                let real = try AVAudioPlayer(contentsOf: url).duration
                guard real > 0, abs(real - clip.duration) <= durationTolerance else {
                    problems.append("\(key): the file is \(String(format: "%.2f", real)) s but the manifest says \(String(format: "%.2f", clip.duration)) s.")
                    continue
                }
                // Keep the measured length: it's what the announcement timing should use.
                manifest.clips[key] = .init(file: name, duration: real)
            } catch {
                problems.append("\(key): the clip can't be read.")
            }
        }
        guard problems.isEmpty else { throw Failure.invalid(problems) }
        try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("manifest.json"))

        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: folder)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var installed = folder
        try? installed.setResourceValues(values)
        return manifest
    }

    static func load(from folder: URL) -> VoicePackManifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let m = try? JSONDecoder().decode(VoicePackManifest.self, from: data), m.problems.isEmpty else { return nil }
        return m
    }
}
