// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "MuseRun",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(name: "MuseRun", swiftSettings: settings),
        .testTarget(name: "MuseRunTests", dependencies: ["MuseRun"], swiftSettings: settings),
    ],
    swiftLanguageModes: [.v6]
)
