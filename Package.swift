// swift-tools-version: 6.2
import PackageDescription

let core = "CoreAISamplesKit/Sources/"
let settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]
let tokenizers: [Target.Dependency] = [
    .product(name: "Hub", package: "swift-transformers"),
    .product(name: "Tokenizers", package: "swift-transformers"),
]

func component(
    _ name: String, _ dependencies: [Target.Dependency] = [], resources: Bool = false
) -> Target {
    .target(
        name: name, dependencies: dependencies, path: core + name,
        resources: resources ? [.process("Resources")] : [], swiftSettings: settings)
}

let package = Package(
    name: "CATKit",
    defaultLocalization: "en",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "FeatureStore", targets: ["FeatureStore"]),
        .library(name: "CATKit", targets: ["CATKit"]),
        .library(name: "CATKitModels", targets: ["CATKitModels", "FeatureStore"]),
        .library(name: "CATKitRuntime", targets: ["CATKitRuntime"]),
    ],
    dependencies: [
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.3.4"),
        .package(url: "https://github.com/huggingface/swift-jinja.git", exact: "2.5.1"),
    ],
    targets: [
        .target(name: "CATKit", dependencies: ["ToolContract", "ToolSharingHost"], swiftSettings: settings),
        .target(
            name: "CATKitModels", dependencies: ["ToolContract", "ModelLibraryFeature", "ModelLibraryStorage"],
            swiftSettings: settings),
        .target(
            name: "CATKitRuntime", dependencies: ["LocalToolsRuntime", "ToolSharingHost"], swiftSettings: settings),
        .testTarget(
            name: "CATKitTests",
            dependencies: ["CATKit", "CATKitModels", "CATKitRuntime", "ToolSharingHost", "ToolContract"],
            swiftSettings: settings + [.enableUpcomingFeature("MemberImportVisibility")]),
        .testTarget(
            name: "FeatureStoreTests", dependencies: ["FeatureStore"], path: "CoreAISamplesKit/Tests/FeatureStoreTests",
            swiftSettings: settings),
        component("ToolContract"),
        component("ToolSharingHost", ["ToolContract"]),
        .target(
            name: "CoreAIBackend", dependencies: tokenizers + [.product(name: "Jinja", package: "swift-jinja")],
            path: core + "CoreAIBackend", resources: [.process("Resources")]),
        component("EmbeddingCore"),
        component("EmbeddingRuntime", ["EmbeddingCore"] + tokenizers),
        component("FeatureStore"),
        component("GLiNERCore", resources: true),
        component("GLiNERRuntime", ["GLiNERCore"] + tokenizers),
        component("ImageGenerationCore"),
        component("SpeechCore"),
        component("SpeechAssets", ["SpeechCore"], resources: true),
        component("ModelLibraryFeature", ["FeatureStore", "ToolContract"]),
        component(
            "ModelLibraryStorage",
            ["ModelLibraryFeature", "GLiNERRuntime", "EmbeddingRuntime", "ImageGenerationCore", "SpeechAssets"],
            resources: true),
        component(
            "LocalToolsRuntime",
            [
                "CoreAIBackend", "EmbeddingCore", "EmbeddingRuntime", "ModelLibraryFeature", "ModelLibraryStorage",
                "ToolContract",
            ]),
    ]
)
