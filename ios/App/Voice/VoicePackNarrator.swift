import AVFoundation
import NavCore

/// Plays voice-pack clips back to back with 60 ms gaps. If a fixed phrase is missing or a clip won't
/// open, the iPhone voice says the whole sentence, so two voices never share one.
final class VoicePackNarrator: NSObject, Narrator, AVAudioPlayerDelegate {
    private let manifest: VoicePackManifest
    private let folder: URL
    private let iPhoneVoice: SystemNarrator
    private var players: [AVAudioPlayer] = []

    var durationEstimator: any ClipDurationEstimating { VoicePackDurationEstimator(manifest: manifest) }

    init(manifest: VoicePackManifest, folder: URL, iPhoneVoice: SystemNarrator) {
        self.manifest = manifest
        self.folder = folder
        self.iPhoneVoice = iPhoneVoice
    }

    func speak(_ utterance: Utterance) {
        guard !utterance.text.isEmpty else { return }
        stopClips()
        iPhoneVoice.stop()
        guard let plan = manifest.plan(for: utterance) else {
            DebugLog.shared.write("voice pack: a fixed phrase is missing, using the iPhone voice")
            iPhoneVoice.speak(utterance)
            return
        }
        if !plan.droppedStreets.isEmpty { DebugLog.shared.write("voice pack: no clip for \(plan.droppedStreets.joined(separator: ", "))") }
        if !play(plan) {
            DebugLog.shared.write("voice pack: clips won't play, using the iPhone voice")
            stopClips()
            iPhoneVoice.speak(utterance)
        }
    }

    func stop() {
        stopClips()
        iPhoneVoice.stop()
    }

    /// Opens every clip before starting any, then schedules them all on the audio clock so gaps are exact.
    private func play(_ plan: VoicePlan) -> Bool {
        NavAudioSession.activate()
        players = plan.clips.compactMap { try? AVAudioPlayer(contentsOf: folder.appendingPathComponent($0.file)) }
        guard players.count == plan.clips.count, let first = players.first, players.allSatisfy({ $0.prepareToPlay() }) else { return false }
        players.last?.delegate = self
        var start = first.deviceCurrentTime + 0.05
        for p in players {
            guard p.play(atTime: start) else { return false }
            start += p.duration + VoicePlan.gap
        }
        return true
    }

    private func stopClips() {
        players.last?.delegate = nil
        players.forEach { $0.stop() }
        players = []
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === players.last else { return }
        players = []
        NavAudioSession.deactivate()
    }
}
