// swift-tools-version: 6.0
import PackageDescription

// Builds stories from Wikipedia with exactly the code the app uses (NavCore WikiStories). Runs on Linux and macOS.
let package = Package(
    name: "wikistories",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../../NavCore")],
    targets: [.executableTarget(name: "wikistories", dependencies: ["NavCore"], swiftSettings: [.swiftLanguageMode(.v5)])]
)
