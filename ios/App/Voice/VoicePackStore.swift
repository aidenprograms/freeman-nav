import Foundation
import NavCore
import Observation

/// Who gives directions: The Deceased (bundled), a pack you imported or recorded, or the iPhone voice.
enum VoiceChoice: String, CaseIterable { case deceased, imported, iPhone }

/// The voices. An imported or recorded pack stays on this phone, outside backups.
@MainActor
@Observable
final class VoicePackStore {
    /// The pack that's speaking; nil for the iPhone voice.
    private(set) var manifest: VoicePackManifest?
    /// Your own pack, whether or not it's the one in use.
    private(set) var imported: VoicePackManifest?
    /// Applies from the next trip.
    private(set) var choice: VoiceChoice
    private(set) var isImporting = false
    private(set) var message: String?
    /// Street names with no clip: the iPhone voice says them, or they're left out. Applies from the next trip.
    var streetNames: StreetNameVoice = StreetNameVoice(rawValue: UserDefaults.standard.string(forKey: "streetNames") ?? "") ?? .iPhoneVoice {
        didSet {
            UserDefaults.standard.set(streetNames.rawValue, forKey: "streetNames")
            apply()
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
    var folderURL: URL { choice == .deceased ? Self.bundled ?? Self.folder : Self.folder }

    static let deceasedName = "The Deceased"
    private static let bundled = Bundle.main.url(forResource: "TheDeceased", withExtension: nil)

    init() {
        narrator = iPhoneVoice
        let own = VoicePackInstaller.load(from: Self.folder)
        // Someone who already imported or recorded a voice keeps it. Everyone else gets The Deceased.
        let saved = UserDefaults.standard.string(forKey: "voiceChoice").flatMap(VoiceChoice.init(rawValue:))
        choice = saved ?? (own != nil ? .imported : .deceased)
        imported = own
        apply()
    }

    func choose(_ c: VoiceChoice) {
        choice = c
        UserDefaults.standard.set(c.rawValue, forKey: "voiceChoice")
        apply()
    }

    var name: String { choice == .deceased ? Self.deceasedName : manifest.map { $0.name ?? "Your voice pack" } ?? "iPhone voice" }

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
            imported = installed
            choose(.imported)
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
        imported = nil
        choose(.deceased)
        message = nil
    }

    func playSample() {
        narrator.speak(PhraseComposer.utterance(distance: .quarterMile, maneuver: Maneuver(kind: .turnLeft, street: "Massachusetts Ave"),
                                                then: Maneuver(kind: .keepRight)))
    }

    private func apply() {
        if choice == .imported && imported == nil { choice = .deceased }
        switch choice {
        case .deceased: manifest = Self.bundled.flatMap(VoicePackInstaller.load(from:))
        case .imported: manifest = imported
        case .iPhone: manifest = nil
        }
        let folder = folderURL
        narrator = manifest.map { VoicePackNarrator(manifest: $0, folder: folder, streets: streetNames, iPhoneVoice: iPhoneVoice) } ?? iPhoneVoice
    }
}
