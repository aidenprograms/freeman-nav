import Foundation

/// Problems found in a recorded take. Except for `noSpeech`, the user may keep the take anyway.
public enum TakeWarning: String, Codable, Sendable, CaseIterable {
    case noSpeech, tooLoud, tooQuiet, cutOffStart, cutOffEnd, tooShort, tooLong

    public var message: String {
        switch self {
        case .noSpeech: return "No speech was heard."
        case .tooLoud: return "Too loud: the recording clipped. Move the phone a little farther away."
        case .tooQuiet: return "Too quiet. Move closer to the phone or speak up."
        case .cutOffStart: return "The start may be cut off. Wait a moment after tapping Record."
        case .cutOffEnd: return "The end may be cut off. Wait a moment before tapping Stop."
        case .tooShort: return "Much shorter than expected. Check that every word is there."
        case .tooLong: return "Much longer than expected. Check for extra words or noise."
        }
    }
}

/// Result of the quiet-room check.
public struct RoomCheck: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable { case quiet, acceptable, noisy }
    /// Typical background level in dBFS.
    public var noiseFloorDB: Double
    public var verdict: Verdict
}

/// What to keep of a take and how much to change its volume.
public struct TakeReport: Sendable, Equatable {
    /// Sample range to keep: the speech plus 50 ms on each side.
    public var keep: Range<Int>
    /// Linear gain that brings the speech to the target level without peaks above the ceiling.
    public var gain: Float
    /// Speech level before the gain, in dBFS.
    public var speechLevelDB: Double
    public var peakDB: Double
    public var speechSeconds: Double
    public var warnings: [TakeWarning]
}

/// Measures recorded takes so every clip has the same volume, no edge silence and no surprises.
/// Works on mono float samples (-1...1), so it runs and tests anywhere.
public enum TakeAnalyzer {
    public static let targetLevelDB = -20.0
    public static let peakCeilingDB = -3.0
    public static let quietRoomDB = -60.0
    public static let noisyRoomDB = -50.0
    /// Silence kept at each end after trimming.
    public static let keepSilence = 0.05
    /// Speech this close to the start or end of the recording may have been cut off.
    public static let edge = 0.08
    static let frameSeconds = 0.01
    static let clipLevel: Float = 0.944   // -0.5 dBFS

    public static func dB(_ x: Double) -> Double { x > 1e-6 ? 20 * log10(x) : -120 }

    /// RMS level of each 10 ms frame, in dBFS.
    static func frameLevels(_ s: [Float], rate: Double) -> [Double] {
        let n = max(1, Int(rate * frameSeconds))
        return stride(from: 0, to: s.count, by: n).map { i in
            let f = s[i..<min(i + n, s.count)]
            return dB((f.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(f.count)).squareRoot())
        }
    }

    /// 3 s or so of the room with nobody speaking.
    public static func roomCheck(_ s: [Float], rate: Double) -> RoomCheck {
        let levels = frameLevels(s, rate: rate).sorted()
        let floor = levels.isEmpty ? -120 : levels[levels.count / 2]
        return RoomCheck(noiseFloorDB: floor, verdict: floor <= quietRoomDB ? .quiet : floor <= noisyRoomDB ? .acceptable : .noisy)
    }

    public static func analyze(_ s: [Float], rate: Double, text: String) -> TakeReport {
        let levels = frameLevels(s, rate: rate)
        let frame = max(1, Int(rate * frameSeconds))
        let sorted = levels.sorted()
        let floor = sorted.isEmpty ? -120 : sorted[sorted.count / 10]
        let threshold = max(floor + 12, -50)
        // Speech: runs of at least 30 ms above the threshold, so a click doesn't count.
        var loud = levels.map { $0 >= threshold }
        var i = 0
        while i < loud.count {
            guard loud[i] else { i += 1; continue }
            var j = i
            while j < loud.count && loud[j] { j += 1 }
            if j - i < 3 { for k in i..<j { loud[k] = false } }
            i = j
        }
        let peak = s.reduce(Float(0)) { max($0, abs($1)) }
        guard let first = loud.firstIndex(of: true), let last = loud.lastIndex(of: true) else {
            return TakeReport(keep: 0..<0, gain: 1, speechLevelDB: -120, peakDB: dB(Double(peak)), speechSeconds: 0, warnings: [.noSpeech])
        }
        let start = first * frame, end = min(s.count, (last + 1) * frame)
        var energy = 0.0, count = 0
        for f in first...last where loud[f] {
            for x in s[(f * frame)..<min(s.count, (f + 1) * frame)] { energy += Double(x) * Double(x); count += 1 }
        }
        let level = dB((energy / Double(max(count, 1))).squareRoot())
        let pad = Int(rate * keepSilence)
        let keep = max(0, start - pad)..<min(s.count, end + pad)
        let keptPeak = dB(Double(s[keep].reduce(Float(0)) { max($0, abs($1)) }))
        let gainDB = min(max(targetLevelDB - level, -30), 30, peakCeilingDB - keptPeak)
        let seconds = Double(end - start) / rate

        var warnings: [TakeWarning] = []
        if s.filter({ abs($0) >= clipLevel }).count >= 3 { warnings.append(.tooLoud) }
        if level < -40 { warnings.append(.tooQuiet) }
        if Double(start) / rate < edge { warnings.append(.cutOffStart) }
        if Double(s.count - end) / rate < edge { warnings.append(.cutOffEnd) }
        let expected = expectedSeconds(text)
        if seconds < max(0.12, expected * 0.3) { warnings.append(.tooShort) }
        if seconds > expected * 3 + 1.5 { warnings.append(.tooLong) }
        return TakeReport(keep: keep, gain: Float(pow(10, gainDB / 20)), speechLevelDB: level, peakDB: dB(Double(peak)),
                          speechSeconds: seconds, warnings: warnings)
    }

    /// The kept part at the new volume, with 5 ms fades so the cuts don't click.
    public static func process(_ s: [Float], _ r: TakeReport, rate: Double) -> [Float] {
        var out = s[r.keep].map { $0 * r.gain }
        let fade = min(out.count / 2, Int(rate * 0.005))
        for k in 0..<fade {
            let g = Float(k) / Float(max(fade, 1))
            out[k] *= g
            out[out.count - 1 - k] *= g
        }
        return out
    }

    /// A rough natural length; numbers like "137" take several words to say.
    static func expectedSeconds(_ text: String) -> Double {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).reduce(0.0) { sum, w in
            sum + (w.allSatisfy(\.isNumber) ? max(1, Double(w.count) * 1.5) : 1)
        }
        return 0.35 * max(words, 1)
    }
}
