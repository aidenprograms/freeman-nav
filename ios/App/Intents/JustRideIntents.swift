import AppIntents

/// "Start Just Ride" for Siri and Shortcuts. In Shortcuts: Automation, Bluetooth, your car, Start Just Ride.
struct StartJustRideIntent: AudioPlaybackIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Start Just Ride"
    static let description = IntentDescription("Tells stories about the places around you as you go. No destination needed.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        model.setUp()
        // Location may start with the app closed only if it's allowed "Always"; otherwise the app has to open first.
        if !model.location.canStartInBackground {
            throw needsToContinueInForegroundError("Open CorpseGPS to start Just Ride. To skip this step, set Location to Always for CorpseGPS in the Settings app.") {
                AppModel.shared.startJustRide()
            }
        }
        model.startJustRide()
        return .result()
    }
}

struct StopJustRideIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Just Ride"
    static let description = IntentDescription("Ends Just Ride.")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.endJustRide()
        return .result()
    }
}

struct CorpseGPSShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartJustRideIntent(), phrases: ["Start Just Ride in \(.applicationName)", "Just ride with \(.applicationName)"],
                    shortTitle: "Just Ride", systemImageName: "text.book.closed.fill")
        AppShortcut(intent: StopJustRideIntent(), phrases: ["Stop Just Ride in \(.applicationName)"], shortTitle: "Stop Just Ride", systemImageName: "stop.fill")
    }
}
