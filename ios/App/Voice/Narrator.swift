import AVFoundation
import AudioToolbox
import NavCore

/// Speaks NavCore utterances. Phase 4 ships the system voice; Phase 6 adds VoicePackNarrator
/// (pre-rendered clips played with AVQueuePlayer) behind this same protocol.
protocol Narrator: AnyObject {
    func speak(_ utterance: Utterance)
    func stop()
}

/// Shared audio-session handling: duck music and podcasts while a prompt plays.
enum NavAudioSession {
    static func activate() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Short tone for the optional over-the-limit alert.
    static func chime() {
        AudioServicesPlaySystemSound(1057)
    }
}

final class SystemNarrator: NSObject, Narrator, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate

    override init() {
        super.init()
        synth.delegate = self
    }

    func speak(_ utterance: Utterance) {
        let text = utterance.text
        guard !text.isEmpty else { return }
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        NavAudioSession.activate()
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = rate
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        NavAudioSession.deactivate()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if !synth.isSpeaking { NavAudioSession.deactivate() }
    }
}
