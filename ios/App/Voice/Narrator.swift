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

    /// Called when a part of a voice-pack sentence has been said; the audio session stays on for the rest.
    private var onPartDone: (() -> Void)?

    func speak(_ utterance: Utterance) {
        let text = utterance.text
        guard !text.isEmpty else { return }
        onPartDone = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        NavAudioSession.activate()
        synth.speak(make(text))
    }

    /// Says one part of a sentence (a street name in a voice-pack sentence), then calls `done`.
    func speakPart(_ text: String, done: @escaping () -> Void) {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        onPartDone = done
        synth.speak(make(text))
    }

    private func make(_ text: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.rate = rate
        return u
    }

    func stop() {
        onPartDone = nil
        synth.stopSpeaking(at: .immediate)
        NavAudioSession.deactivate()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if let done = onPartDone {
            onPartDone = nil
            done()
        } else if !synth.isSpeaking {
            NavAudioSession.deactivate()
        }
    }
}
