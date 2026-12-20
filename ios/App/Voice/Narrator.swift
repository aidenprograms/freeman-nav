import AVFoundation
import AudioToolbox
import NavCore

/// Speaks NavCore utterances: SystemNarrator (the iPhone voice) or VoicePackNarrator (imported clips).
protocol Narrator: AnyObject {
    /// How long this narrator takes to say something; prompts are timed from it.
    var durationEstimator: any ClipDurationEstimating { get }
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
    var durationEstimator: any ClipDurationEstimating { DefaultDurationEstimator() }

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
