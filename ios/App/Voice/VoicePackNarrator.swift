import AVFoundation
import NavCore

/// Plays voice-pack clips with 60 ms gaps. A street name with no clip is said by the iPhone voice, or
/// left out, by the user's setting. If a fixed phrase is missing or a clip won't open, the iPhone voice
/// says the whole sentence.
final class VoicePackNarrator: NSObject, Narrator, AVAudioPlayerDelegate {
    private let manifest: VoicePackManifest
    private let folder: URL
    private let streets: StreetNameVoice
    private let iPhoneVoice: SystemNarrator
    /// Runs of clips scheduled together, and iPhone-voice parts between them.
    private enum Segment { case clips([AVAudioPlayer]), spoken(String) }
    private var segments: [Segment] = []
    private var playing: [AVAudioPlayer] = []
    /// Bumped on every new sentence and stop, so a late callback from an old sentence does nothing.
    private var generation = 0

    var durationEstimator: any ClipDurationEstimating { VoicePackDurationEstimator(manifest: manifest, streets: streets) }

    init(manifest: VoicePackManifest, folder: URL, streets: StreetNameVoice, iPhoneVoice: SystemNarrator) {
        self.manifest = manifest
        self.folder = folder
        self.streets = streets
        self.iPhoneVoice = iPhoneVoice
    }

    func speak(_ utterance: Utterance) {
        guard !utterance.text.isEmpty else { return }
        stop()
        guard let plan = manifest.plan(for: utterance, streets: streets) else {
            DebugLog.shared.write("voice pack: a fixed phrase is missing, using the iPhone voice")
            iPhoneVoice.speak(utterance)
            return
        }
        if !plan.droppedStreets.isEmpty { DebugLog.shared.write("voice pack: no clip for \(plan.droppedStreets.joined(separator: ", ")), left out") }
        guard let prepared = prepare(plan) else {
            DebugLog.shared.write("voice pack: clips won't play, using the iPhone voice")
            iPhoneVoice.speak(utterance)
            return
        }
        segments = prepared
        NavAudioSession.activate()
        next(generation, delay: 0.05)
    }

    func stop() {
        generation += 1
        playing.last?.delegate = nil
        playing.forEach { $0.stop() }
        playing = []
        segments = []
        iPhoneVoice.stop()
    }

    /// Opens every clip before anything plays, so a broken clip means the iPhone voice says it all.
    private func prepare(_ plan: VoicePlan) -> [Segment]? {
        var out: [Segment] = [], run: [AVAudioPlayer] = []
        for part in plan.parts {
            switch part {
            case .clip(let c):
                guard let p = try? AVAudioPlayer(contentsOf: folder.appendingPathComponent(c.file)), p.prepareToPlay() else { return nil }
                run.append(p)
            case .spoken(let text):
                if !run.isEmpty { out.append(.clips(run)); run = [] }
                out.append(.spoken(text))
            }
        }
        if !run.isEmpty { out.append(.clips(run)) }
        return out
    }

    private func next(_ gen: Int, delay: Double) {
        guard gen == generation else { return }
        guard !segments.isEmpty else { finish(); return }
        switch segments.removeFirst() {
        case .clips(let players):
            playing = players
            players.last?.delegate = self
            guard let first = players.first else { return next(gen, delay: delay) }
            var start = first.deviceCurrentTime + delay
            for p in players {
                guard p.play(atTime: start) else { stop(); return }
                start += p.duration + VoicePlan.gap
            }
        case .spoken(let text):
            let say = { [weak self] in
                guard let self, gen == self.generation else { return }
                self.iPhoneVoice.speakPart(text) { [weak self] in
                    DispatchQueue.main.async { self?.next(gen, delay: VoicePlan.gap) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: say)
        }
    }

    private func finish() {
        playing = []
        NavAudioSession.deactivate()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === playing.last else { return }
        player.delegate = nil
        let gen = generation
        DispatchQueue.main.async { self.next(gen, delay: VoicePlan.gap) }
    }
}
