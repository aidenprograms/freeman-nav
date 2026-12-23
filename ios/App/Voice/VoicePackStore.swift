import Foundation
import NavCore
import Observation

/// The imported voice pack. It stays on this phone, outside backups.
@MainActor
@Observable
final class VoicePackStore {
    private(set) var manifest: VoicePackManifest?
    private(set) var isImporting = false
    private(set) var message: String?
    /// Street names with no clip: the iPhone voice says them, or they're left out. Applies from the next trip.
    var streetNames: StreetNameVoice = StreetNameVoice(rawValue: UserDefaults.standard.string(forKey: "streetNames") ?? "") ?? .iPhoneVoice {
        didSet {
            UserDefaults.standard.set(streetNames.rawValue, forKey: "streetNames")
            use(manifest)
        }
    }
    /// Recording your own pack.
    let recorder = VoiceRecorder()

    @ObservationIgnored private let iPhoneVoice = SystemNarrator()
    /// What speaks right now. A trip keeps the narrator it started with.
    @ObservationIgnored private(set) var narrator: Narrator

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VoicePack", isDirectory: true)
    }

    /// Where the installed pack's clips are (story clips are read from here too).
    var folderURL: URL { Self.folder }

    init() {
        narrator = iPhoneVoice
        use(VoicePackInstaller.load(from: Self.folder))
    }

    func importPack(from url: URL) async {
        guard !isImporting else { return }
        isImporting = true
        message = nil
        defer { isImporting = false }
        let folder = Self.folder
        do {
            let installed = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
                return try VoicePackInstaller.install(zip: url, into: folder)
            }.value
            use(installed)
            message = "Voice pack imported."
            DebugLog.shared.write("voice pack imported: \(installed.clips.count) clips, \(installed.missingFixed.count) fixed phrases missing")
        } catch {
            message = error.localizedDescription
            DebugLog.shared.write("voice pack import failed: \(error.localizedDescription)")
        }
    }

    func remove() {
        narrator.stop()
        try? FileManager.default.removeItem(at: Self.folder)
        use(nil)
        message = nil
    }

    func playSample() {
        narrator.speak(PhraseComposer.utterance(distance: .quarterMile, maneuver: Maneuver(kind: .turnLeft, street: "Massachusetts Ave"),
                                                then: Maneuver(kind: .keepRight)))
    }

    private func use(_ m: VoicePackManifest?) {
        manifest = m
        narrator = m.map { VoicePackNarrator(manifest: $0, folder: Self.folder, streets: streetNames, iPhoneVoice: iPhoneVoice) } ?? iPhoneVoice
    }
}
