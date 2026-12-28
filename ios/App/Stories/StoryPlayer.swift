import AVFoundation
import NavCore

/// Plays one story at a time: a soft two-note tone (so a story is never mistaken for a direction), then the
/// sentences, in the voice pack if it has every line of this story, otherwise in Apple's voice. Never both.
/// Stories use their own synthesizer, so stopping one never cuts off a direction.
@MainActor
final class StoryPlayer: NSObject {
    /// Sentence `index` of the current playback started (index 0 is the linking sentence when there is one).
    var onSentence: ((Int) -> Void)?
    /// The playback ended by itself.
    var onFinished: (() -> Void)?
    /// A call, Siri or an alarm took the audio. The story is paused; the director decides about resuming.
    var onInterrupted: (() -> Void)?
    /// Apple-voice sentence timing, to learn this phone's speaking rate.
    var onMeasured: ((_ words: Int, _ seconds: Double) -> Void)?

    private(set) var current: StoryPlayback?
    private let synth = AVSpeechSynthesizer()
    private var tone: AVAudioPlayer?
    private var clips: [AVAudioPlayer] = []
    private var pauses: [Double] = []
    private var queue: [(index: Int, text: String)] = []
    private var sentenceStart = Date()
    /// Bumped on every play and stop so a late callback from an old story does nothing.
    private var generation = 0
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        synth.delegate = self
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in
                guard let self, self.current != nil else { return }
                self.stop()
                self.onInterrupted?()
            }
        }
    }

    var isPlaying: Bool { current != nil }

    func play(_ p: StoryPlayback, clips recorded: StoryClips, folder: URL) {
        stop()
        generation += 1
        current = p
        let gen = generation
        activateSession()
        let voice = recorded.storyVoice(for: p)
        playTone { [weak self] in
            guard let self, gen == self.generation else { return }
            if case .pack(let list, let skipLink) = voice, self.playClips(list, pauses: list.map { recorded.pause(before: $0, of: p.story) }, skipLink: skipLink, p, folder: folder, gen: gen) {
                return
            }
            self.queue = p.lines.enumerated().map { ($0.offset, $0.element.text) }
            self.speakNext(gen)
        }
    }

    /// Fades out over about a second (a direction is coming). The director has already paused the story.
    func fadeOut() {
        guard current != nil else { return }
        let gen = generation
        if !clips.isEmpty {
            clips.forEach { $0.setVolume(0, fadeDuration: 0.8) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.stop()
            }
        } else {
            queue = []
            // Apple's voice can't fade; it stops at the end of the current word.
            synth.stopSpeaking(at: .word)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.stop()
            }
        }
    }

    /// Stops at once (a direction is starting, Skip, or Quiet).
    func stop() {
        generation += 1
        current = nil
        queue = []
        tone?.stop(); tone = nil
        clips.forEach { $0.delegate = nil; $0.stop() }
        clips = []
        clipPlaying = nil; clipDone = nil; speaking = nil
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        deactivateSession()
    }

    // MARK: audio session

    /// Stories pause podcasts and audiobooks and lower music, like a passenger talking.
    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
    }

    private func deactivateSession() {
        // Directions may be speaking on the shared session; leave it to them.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: tone

    private func playTone(then go: @escaping () -> Void) {
        guard let p = try? AVAudioPlayer(data: Self.toneData) else { go(); return }
        tone = p
        p.volume = 0.5
        p.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.toneLength + 0.25) { go() }
    }

    static let toneLength = 0.42

    /// Two soft rising notes (E5 then A5), each faded in and out. 16-bit mono WAV made in memory.
    static let toneData: Data = {
        let rate = 22050.0
        var samples: [Int16] = []
        for (freq, len) in [(659.25, 0.18), (880.0, 0.24)] {
            let n = Int(rate * len)
            for i in 0..<n {
                let t = Double(i) / rate
                let env = sin(Double.pi * Double(i) / Double(n))      // soft attack and release
                let v = 0.22 * env * env * sin(2 * .pi * freq * t)
                samples.append(Int16(max(-1, min(1, v)) * 32767))
            }
        }
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        samples.forEach { u16(UInt16(bitPattern: $0)) }
        return d
    }()

    // MARK: Apple voice

    private func speakNext(_ gen: Int) {
        guard gen == generation else { return }
        guard !queue.isEmpty else { finish(gen); return }
        let (index, text) = queue.removeFirst()
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-US")
        u.postUtteranceDelay = 0.25
        sentenceStart = Date()
        speaking = u
        onSentence?(index)
        synth.speak(u)
    }

    private func finish(_ gen: Int) {
        guard gen == generation else { return }
        current = nil
        deactivateSession()
        onFinished?()
    }

    // MARK: voice pack clips

    /// Opens every clip first; if one won't open, returns false and the whole story goes to Apple's voice.
    private func playClips(_ list: [VoicePackManifest.Clip], pauses: [Double], skipLink: Bool, _ p: StoryPlayback, folder: URL, gen: Int) -> Bool {
        var players: [AVAudioPlayer] = []
        for c in list {
            guard let pl = try? AVAudioPlayer(contentsOf: folder.appendingPathComponent(c.file)), pl.prepareToPlay() else { return false }
            players.append(pl)
        }
        clips = players
        self.pauses = pauses
        // Line numbers as the director counts them: the link is 0 when the playback has one.
        let firstIndex = (p.connector != nil && skipLink) ? 1 : 0
        playClip(0, firstIndex: firstIndex, gen: gen)
        return true
    }

    private func playClip(_ i: Int, firstIndex: Int, gen: Int) {
        guard gen == generation else { return }
        guard i < clips.count else { finish(gen); return }
        onSentence?(firstIndex + i)
        let pl = clips[i]
        pl.delegate = self
        clipPlaying = pl
        pl.play()
        clipDone = { [weak self] in
            let next = self?.pauses.indices.contains(i + 1) == true ? self!.pauses[i + 1] : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + next) { self?.playClip(i + 1, firstIndex: firstIndex, gen: gen) }
        }
    }
    private var clipDone: (() -> Void)?
    private var clipPlaying: AVAudioPlayer?
    private var speaking: AVSpeechUtterance?
}

extension StoryPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let words = u.speechString.split(separator: " ").count
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            // Only the sentence this story is speaking right now moves it on; a late callback does nothing.
            guard let cur = self.speaking, ObjectIdentifier(cur) == id else { return }
            self.speaking = nil
            self.onMeasured?(words, Date().timeIntervalSince(self.sentenceStart))
            self.speakNext(self.generation)
        }
    }
}

extension StoryPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor in
            guard let cur = self.clipPlaying, ObjectIdentifier(cur) == id else { return }
            self.clipPlaying = nil
            let next = self.clipDone
            self.clipDone = nil
            next?()
        }
    }
}
