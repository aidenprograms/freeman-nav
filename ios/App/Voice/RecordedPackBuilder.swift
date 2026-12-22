import AVFoundation
import Foundation
import NavCore
import ZIPFoundation

/// Reads and writes mono float audio.
enum AudioIO {
    enum Failure: LocalizedError {
        case unreadable(String), renderFailed
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "\(name) can't be read."
            case .renderFailed: return "A clip couldn't be sped up."
            }
        }
    }

    static func read(_ url: URL) throws -> (samples: [Float], rate: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { throw Failure.unreadable(url.lastPathComponent) }
        let n = Int(buffer.frameLength), channels = Int(format.channelCount)
        // Mixed down to mono if needed.
        let samples = (0..<n).map { i in (0..<channels).reduce(Float(0)) { $0 + data[$1][i] } / Float(channels) }
        return (samples, format.sampleRate)
    }

    static func buffer(_ samples: [Float], rate: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(samples.count, 1))) else { return nil }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return b
    }

    /// Lossless CAF for takes, or AAC .m4a for the pack.
    static func write(_ samples: [Float], rate: Double, to url: URL, aac: Bool) throws {
        guard let b = buffer(samples, rate: rate) else { throw Failure.unreadable(url.lastPathComponent) }
        let settings: [String: Any] = aac
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
               AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        try? FileManager.default.removeItem(at: url)
        // The file is finished when it goes out of scope.
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: b)
    }

    static func seconds(_ url: URL) throws -> Double {
        let f = try AVAudioFile(forReading: url)
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// Faster by `rate` with the pitch kept (AVAudioUnitTimePitch, rendered offline).
    static func speedUp(_ samples: [Float], sampleRate: Double, by rate: Float) throws -> [Float] {
        guard let input = buffer(samples, rate: sampleRate) else { throw Failure.renderFailed }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
        pitch.rate = rate
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: input.format)
        engine.connect(pitch, to: engine.mainMixerNode, format: input.format)
        let chunk: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: input.format, maximumFrameCount: chunk)
        try engine.start()
        defer { engine.stop() }
        player.scheduleBuffer(input)
        player.play()
        // Extra time for the effect's delay; the silence is trimmed afterward.
        let total = Int(Double(samples.count) / Double(rate) + sampleRate * 0.3)
        guard let part = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else { throw Failure.renderFailed }
        var out: [Float] = []
        out.reserveCapacity(total)
        while out.count < total {
            let n = AVAudioFrameCount(min(Int(chunk), total - out.count))
            guard try engine.renderOffline(n, to: part) == .success, let d = part.floatChannelData else { throw Failure.renderFailed }
            out += UnsafeBufferPointer(start: d[0], count: Int(part.frameLength))
        }
        return out
    }
}

/// Turns the user's recorded takes into a voicepack.zip in the same format as the computer-built packs,
/// so the same installer checks it. Slow; call off the main thread.
enum RecordedPackBuilder {
    static let speed: Float = 1.12

    /// - Parameter takes: phrase key -> processed take (trimmed, leveled).
    static func build(takes: [String: URL], speedUp: Bool, name: String, zip: URL, progress: (Double) -> Void = { _ in }) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("voicepack-build-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var clips: [String: VoicePackManifest.Clip] = [:]
        for (i, key) in takes.keys.sorted().enumerated() {
            let (samples, rate) = try AudioIO.read(takes[key]!)
            var out = samples
            if speedUp {
                let fast = try AudioIO.speedUp(samples, sampleRate: rate, by: speed)
                // Only trim the delay the effect adds; the volume was already set when the take was saved.
                var r = TakeAnalyzer.analyze(fast, rate: rate, text: "")
                r.gain = 1
                out = r.keep.isEmpty ? fast : TakeAnalyzer.process(fast, r, rate: rate)
            }
            let file = String(format: "clips/%05d.m4a", i + 1)
            let url = work.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AudioIO.write(out, rate: rate, to: url, aac: true)
            clips[key] = .init(file: file, duration: try AudioIO.seconds(url))
            progress(Double(i + 1) / Double(takes.count))
        }
        let manifest = VoicePackManifest(format: VoicePackManifest.supportedFormat, name: name, clips: clips)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(manifest).write(to: work.appendingPathComponent("manifest.json"))

        try? fm.removeItem(at: zip)
        let archive = try Archive(url: zip, accessMode: .create)
        // Deflate: Apple's AAC writer pads each file with about 60 KB of zeros.
        try archive.addEntry(with: "manifest.json", relativeTo: work, compressionMethod: .deflate)
        for c in clips.values.sorted(by: { $0.file < $1.file }) { try archive.addEntry(with: c.file, relativeTo: work, compressionMethod: .deflate) }
    }
}
