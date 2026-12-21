// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MuseRun",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(
            name: "MuseRun",
            swiftSettings: [
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(name: "MuseRunTests", dependencies: ["MuseRun"]),
    ],
    swiftLanguageModes: [.v6]
)
