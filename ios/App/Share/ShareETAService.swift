import Foundation
import MessageUI
import SwiftUI

/// Client for the shared-ETA Cloudflare Worker (share-eta/). The write token lives only in
/// memory for the length of the trip; if the app is killed, the trip simply expires.
@MainActor
final class ShareETAService {
    struct Trip { let id: String; let token: String; let viewerURL: URL }

    private(set) var trip: Trip?
    private var lastSent = Date.distantPast
    var isAvailable: Bool { BuildConfig.etaServerURL != nil }

    func start(destinationName: String?) async throws -> URL {
        guard let base = BuildConfig.etaServerURL else { throw URLError(.unsupportedURL) }
        var req = URLRequest(url: base.appendingPathComponent("api/trip"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["destName": destinationName ?? ""])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 201,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["tripId"] as? String, let token = obj["writeToken"] as? String,
              let viewer = (obj["viewerUrl"] as? String).flatMap(URL.init(string:)) else {
            throw URLError(.badServerResponse)
        }
        trip = Trip(id: id, token: token, viewerURL: viewer)
        lastSent = .distantPast
        return viewer
    }

    /// Sends the latest position at most every 20 seconds.
    func update(lat: Double, lon: Double, heading: Double?, speedMph: Double?, eta: Date, remainingMiles: Double, destinationName: String?) {
        guard let trip, let base = BuildConfig.etaServerURL, Date().timeIntervalSince(lastSent) >= 20 else { return }
        lastSent = Date()
        var body: [String: Any] = ["lat": lat, "lon": lon, "etaEpoch": Int(eta.timeIntervalSince1970), "remainingMiles": remainingMiles]
        if let heading { body["heading"] = heading }
        if let speedMph { body["speedMph"] = speedMph }
        if let destinationName { body["destName"] = destinationName }
        var req = URLRequest(url: base.appendingPathComponent("api/trip/\(trip.id)/update"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Bearer \(trip.token)", forHTTPHeaderField: "authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        Task.detached { _ = try? await URLSession.shared.data(for: req) }
    }

    func end() {
        guard let trip, let base = BuildConfig.etaServerURL else { return }
        self.trip = nil
        var req = URLRequest(url: base.appendingPathComponent("api/trip/\(trip.id)/end"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(trip.token)", forHTTPHeaderField: "authorization")
        Task.detached { _ = try? await URLSession.shared.data(for: req) }
    }
}

/// Pre-filled text message. iOS never lets an app send texts on its own; Aiden taps Send.
struct MessageComposeView: UIViewControllerRepresentable {
    var recipients: [String]
    var body: String
    var onFinish: () -> Void

    static var canSend: Bool { MFMessageComposeViewController.canSendText() }

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.recipients = recipients
        vc.body = body
        vc.messageComposeDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            controller.dismiss(animated: true)
            onFinish()
        }
    }
}
