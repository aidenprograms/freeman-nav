import SwiftUI

@main
struct FreemanNavApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .tint(Theme.signGreen)
                .task { await model.onLaunch() }
        }
    }
}

/// Values injected at build time through Info.plist (see ios/project.yml and build-ios.yml).
enum BuildConfig {
    static func string(_ key: String) -> String? {
        guard let v = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !v.isEmpty, !v.hasPrefix("$(") else { return nil }
        return v
    }
    /// "owner/repo" of the GitHub repository, used for road data downloads.
    static var gitHubRepo: String? { string("FNGitHubRepo") }
    /// Base URL of the shared-ETA Cloudflare Worker, e.g. https://freeman-eta.<you>.workers.dev
    static var etaServerURL: URL? { string("FNETAServerURL").flatMap(URL.init(string:)) }
    static var roadPacksURL: URL? {
        gitHubRepo.flatMap { URL(string: "https://github.com/\($0)/releases/download/roads-v2/") }
    }
}
