import AVFoundation
import Foundation
import NavCore
import Observation
import Speech

/// Records the user's own voice pack, one phrase at a time. Every take is saved the moment it's
/// recorded, so the user can stop and finish later. Recordings stay on this phone, outside backups.
@MainActor
@Observable
final class VoiceRecorder: NSObject {
    enum State: Equatable { case idle, checkingRoom, recording(String), analyzing, playing, building(Double) }

    private(set) var progress = RecordingProgress()
    private(set) var state: State = .idle
    /// The room check of this session; recording needs one.
    private(set) var room: RoomCheck?
    /// Latest take's problems, shown under the phrase.
    private(set) var lastWarnings: [String: [TakeWarning]] = [:]
    private(set) var message: String?
    private(set) var micDenied = false

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VoiceRecording", isDirectory: true)
    }
    private var progressURL: URL { Self.folder.appendingPathComponent("progress.json") }
    var exportURL: URL { Self.folder.appendingPathComponent("My voice.zip") }
    private func takeURL(_ file: String) -> URL { Self.folder.appendingPathComponent(file) }

    override init() {
        super.init()
        if let data = try? Data(contentsOf: progressURL), let p = try? JSONDecoder().decode(RecordingProgress.self, from: data) {
            progress = p.takes.values.allSatisfy { FileManager.default.fileExists(atPath: takeURL($0.file).path) } ? p : pruned(p)
        }
    }

    /// Drops takes whose files are gone, so the list never claims a recording that isn't there.
    private func pruned(_ p: RecordingProgress) -> RecordingProgress {
        var q = p
        q.takes = p.takes.filter { FileManager.default.fileExists(atPath: takeURL($0.value.file).path) }
        return q
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            var dir = Self.folder, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            try JSONEncoder().encode(progress).write(to: progressURL, options: .atomic)
        } catch {
            message = "Progress couldn't be saved: \(error.localizedDescription)"
        }
    }

    var hasExport: Bool { FileManager.default.fileExists(atPath: exportURL.path) }
    func take(_ key: String) -> RecordedTake? { progress.takes[key] }

    func setSpeedUp(_ on: Bool) {
        progress.speedUp = on
        save()
    }

    // MARK: audio session

    private func startSession() -> Bool {
        let s = AVAudioSession.sharedInstance()
        do {
            // Measurement mode turns off automatic gain and voice processing, so every take is measured the same way.
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try s.setActive(true)
            return true
        } catch {
            message = "The microphone isn't available: \(error.localizedDescription)"
            return false
        }
    }

    private func endSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func micAllowed() async -> Bool {
        let ok = await AVAudioApplication.requestRecordPermission()
        micDenied = !ok
        return ok
    }

    private func newRecorder(_ url: URL) throws -> AVAudioRecorder {
        let r = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        guard r.prepareToRecord() else { throw AudioIO.Failure.unreadable(url.lastPathComponent) }
        return r
    }

    // MARK: room check

    func checkRoom() async {
        guard state == .idle, await micAllowed(), startSession() else { return }
        state = .checkingRoom
        message = nil
        defer { state = .idle; endSession() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("room.caf")
        do {
            let r = try newRecorder(url)
            r.record()
            try await Task.sleep(for: .seconds(3))
            r.stop()
            let (s, rate) = try AudioIO.read(url)
            // Skip the first quarter second: the microphone settles.
            room = TakeAnalyzer.roomCheck(Array(s.dropFirst(Int(rate / 4))), rate: rate)
            try? FileManager.default.removeItem(at: url)
        } catch {
            message = "The room check failed: \(error.localizedDescription)"
        }
    }

    // MARK: takes

    func startRecording(_ key: String) async {
        guard state == .idle, room != nil, await micAllowed(), startSession() else { return }
        message = nil
        do {
            let r = try newRecorder(FileManager.default.temporaryDirectory.appendingPathComponent("take.caf"))
            r.record(forDuration: 15)
            recorder = r
            state = .recording(key)
        } catch {
            message = "Recording couldn't start: \(error.localizedDescription)"
            endSession()
        }
    }

    func stopRecording() async {
        guard case .recording(let key) = state, let r = recorder else { return }
        r.stop()
        recorder = nil
        state = .analyzing
        defer { if state == .analyzing { state = .idle } }
        let raw = r.url, text = RecordingProgress.order.first { $0.key == key }?.text ?? ""
        let file = key.replacingOccurrences(of: "[^A-Za-z0-9._]", with: "_", options: .regularExpression) + "-\(UUID().uuidString.prefix(8)).caf"
        let target = takeURL(file)
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let report = try await Task.detached(priority: .userInitiated) { () throws -> TakeReport in
                let (s, rate) = try AudioIO.read(raw)
                let r = TakeAnalyzer.analyze(s, rate: rate, text: text)
                if !r.warnings.contains(.noSpeech) { try AudioIO.write(TakeAnalyzer.process(s, r, rate: rate), rate: rate, to: target, aac: false) }
                return r
            }.value
            try? FileManager.default.removeItem(at: raw)
            lastWarnings[key] = report.warnings
            guard !report.warnings.contains(.noSpeech) else { return }
            if let old = progress.takes[key] { try? FileManager.default.removeItem(at: takeURL(old.file)) }
            progress.record(key, RecordedTake(file: file, seconds: Double(report.keep.count) / 48_000, warnings: report.warnings))
            save()
            endSession()
            if RecordingProgress.sideKeys.contains(key) { await checkSide(key) }
        } catch {
            message = "The take couldn't be saved: \(error.localizedDescription)"
        }
    }

    func play(_ key: String) {
        guard state == .idle, let t = progress.takes[key] else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio)
        try? s.setActive(true)
        player = try? AVAudioPlayer(contentsOf: takeURL(t.file))
        player?.delegate = self
        if player?.play() == true { state = .playing } else { message = "The take can't be played." }
    }

    func stopPlaying() {
        player?.stop()
        player = nil
        if state == .playing { state = .idle }
    }

    // MARK: left/right safety

    func confirm(_ key: String) {
        guard let t = progress.takes[key] else { return }
        progress.confirm(key, takeId: t.id)
        save()
    }

    /// The user heard the wrong thing: the take is thrown away and must be recorded again.
    func reject(_ key: String) {
        guard let t = progress.takes.removeValue(forKey: key) else { return }
        try? FileManager.default.removeItem(at: takeURL(t.file))
        save()
    }

    /// On-device speech recognition, never a server. No match is biased toward the expected words.
    func checkSide(_ key: String) async {
        guard let t = progress.takes[key], let text = RecordingProgress.order.first(where: { $0.key == key })?.text else { return }
        let result = await Self.recognize(takeURL(t.file))
        progress.setSideCheck(key, takeId: t.id, result.map { SideCheck.evaluate(expected: text, heard: $0) } ?? .unavailable)
        save()
    }

    func checkUncheckedSides() async {
        for key in RecordingProgress.sideKeys where progress.takes[key] != nil && progress.takes[key]?.sideCheck == nil {
            await checkSide(key)
        }
    }

    /// What was heard, or nil if recognition isn't allowed or can't run on this phone.
    private static func recognize(_ url: URL) async -> String? {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
        guard status == .authorized, let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return await withCheckedContinuation { (done: CheckedContinuation<String?, Never>) in
            let once = Once()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal { once.run { done.resume(returning: result.bestTranscription.formattedString) } }
                else if error != nil { once.run { done.resume(returning: "") } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { task.cancel(); once.run { done.resume(returning: nil) } }
        }
    }

    // MARK: building

    var blockers: [String] { progress.blockers }

    /// Builds the pack from every take and hands it to the importer's checks. The current pack stays until that passes.
    func build(into store: VoicePackStore) async {
        guard state == .idle, blockers.isEmpty else { return }
        state = .building(0)
        message = nil
        defer { state = .idle }
        let takes = progress.takes.mapValues { takeURL($0.file) }, speedUp = progress.speedUp, zip = exportURL
        do {
            try await Task.detached(priority: .userInitiated) {
                try RecordedPackBuilder.build(takes: takes, speedUp: speedUp, name: "My voice", zip: zip) { done in
                    Task { @MainActor [weak self] in if case .building = self?.state { self?.state = .building(done) } }
                }
            }.value
            await store.importPack(from: zip)
            message = store.manifest?.name == "My voice" ? "Your voice is now the narrator." : store.message
        } catch {
            message = "The pack couldn't be built: \(error.localizedDescription)"
        }
    }

    func deleteAll() {
        stopPlaying()
        try? FileManager.default.removeItem(at: Self.folder)
        progress = RecordingProgress()
        lastWarnings = [:]
        room = nil
    }
}

extension VoiceRecorder: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            if self.state == .playing { self.state = .idle }
        }
    }
}

/// Runs its closure at most once, from any thread.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        f()
    }
}
