import Foundation

/// Plain-text log Aiden can export from Settings. Raw MapKit instruction strings and parser
/// flags go here so they can be turned into NavCore test fixtures.
final class DebugLog: @unchecked Sendable {
    static let shared = DebugLog()
    private let queue = DispatchQueue(label: "debuglog")
    let url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("corpsegps-debug.log")
    /// The log's name before 1.0.16. Its being there marks an older install.
    static let oldURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("freeman-nav-debug.log")
    private let maxBytes = 2_000_000

    func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        queue.async { [url, maxBytes] in
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int, size > maxBytes {
                try? FileManager.default.removeItem(at: url)
            }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    func clear() { queue.async { [url] in try? FileManager.default.removeItem(at: url) } }
}
