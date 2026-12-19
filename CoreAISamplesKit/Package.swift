// swift-tools-version: 6.2
import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let speechSettings: [SwiftSetting] = [.swiftLanguageMode(.v6)] + approachableConcurrency

let package = Package(
    name: "CoreAISamplesKit",
    defaultLocalization: "en",
    platforms: [
        .macOS("27.0"),
        .iOS("27.0"),
    ],
    products: [
        .library(name: "ToolSharingHost", targets: ["ToolSharingHost"]),
        .library(name: "LocalToolsRuntime", targets: ["LocalToolsRuntime"]),
        .library(name: "ForecastFeature", targets: ["ForecastFeature"]),
        .library(name: "ForecastRuntime", targets: ["ForecastRuntime"]),
        .library(name: "ForecastUI", targets: ["ForecastUI"]),
        .library(name: "ChronosFeature", targets: ["ChronosFeature"]),
        .library(name: "ChronosDemoRuntime", targets: ["ChronosDemoRuntime"]),
        .library(name: "ChronosUI", targets: ["ChronosUI"]),
        .library(name: "ChronosCore", targets: ["ChronosCore"]),
        .library(name: "ChronosRuntime", targets: ["ChronosRuntime"]),
        .executable(name: "chronos-verify", targets: ["chronos-verify"]),
        .library(name: "ReceiptUI", targets: ["ReceiptUI"]),
        .library(name: "ReceiptDemoRuntime", targets: ["ReceiptDemoRuntime"]),
        .library(name: "ReceiptFeature", targets: ["ReceiptFeature"]),
        .library(name: "ReceiptCore", targets: ["ReceiptCore"]),
        .library(name: "ReceiptRuntime", targets: ["ReceiptRuntime"]),
        .library(name: "ImageGenerationCore", targets: ["ImageGenerationCore"]),
        .library(name: "ImageGenerationRuntime", targets: ["ImageGenerationRuntime"]),
        .library(name: "ImageDiagnosticFeature", targets: ["ImageDiagnosticFeature"]),
        .library(name: "ImageGenerationFeature", targets: ["ImageGenerationFeature"]),
        .library(name: "ImageGenerationUI", targets: ["ImageGenerationUI"]),
        .library(name: "ModelLibraryUI", targets: ["ModelLibraryUI"]),
        .library(name: "ModelLibraryFeature", targets: ["ModelLibraryFeature"]),
        .library(name: "ModelLibraryStorage", targets: ["ModelLibraryStorage"]),
        .library(name: "ModelLibraryTransfer", targets: ["ModelLibraryTransfer"]),
        .library(name: "ModelLibraryRuntime", targets: ["ModelLibraryRuntime"]),
        .library(name: "ObjectFinderFeature", targets: ["ObjectFinderFeature"]),
        .library(name: "ObjectFinderCore", targets: ["ObjectFinderCore"]),
        .library(name: "ObjectFinderRuntime", targets: ["ObjectFinderRuntime"]),
        .library(name: "OCRCore", targets: ["OCRCore"]),
        .library(name: "OCRRuntime", targets: ["OCRRuntime"]),
        .library(name: "OCRFeature", targets: ["OCRFeature"]),
        .library(name: "OCRUI", targets: ["OCRUI"]),
        .library(name: "OCRDemoRuntime", targets: ["OCRDemoRuntime"]),
        .executable(name: "object-finder-check", targets: ["object-finder-check"]),
        .library(name: "SpeechCore", targets: ["SpeechCore"]),
        .library(name: "SpeechFeature", targets: ["SpeechFeature"]),
        .library(name: "SpeechRuntime", targets: ["SpeechRuntime"]),
        .library(name: "TruckInspectionFeature", targets: ["TruckInspectionFeature"]),
        .library(name: "TruckInspectionCore", targets: ["TruckInspectionCore"]),
        .library(name: "TruckInspectionRuntime", targets: ["TruckInspectionRuntime"]),
        .library(name: "ImageSearchFeature", targets: ["ImageSearchFeature"]),
        .library(name: "ImageSearchRuntime", targets: ["ImageSearchRuntime"]),
        .library(name: "SpokenSearchFeature", targets: ["SpokenSearchFeature"]),
        .library(name: "SpokenSearchRuntime", targets: ["SpokenSearchRuntime"]),
        .library(name: "VideoSearchFeature", targets: ["VideoSearchFeature"]),
        .library(name: "VideoSearchRuntime", targets: ["VideoSearchRuntime"]),
        .library(name: "EmbeddingCore", targets: ["EmbeddingCore"]),
        .library(name: "EmbeddingRuntime", targets: ["EmbeddingRuntime"]),
        .executable(name: "embedding-verify", targets: ["embedding-verify"]),
        .library(name: "CoreAIBackend", targets: ["CoreAIBackend"]),
        .library(name: "ProductFeature", targets: ["ProductFeature"]),
        .library(name: "ProductCore", targets: ["ProductCore"]),
        .library(name: "ProductRuntime", targets: ["ProductRuntime"]),
        .library(name: "GLiNERCore", targets: ["GLiNERCore"]),
        .library(name: "GLiNERRuntime", targets: ["GLiNERRuntime"]),
        .library(name: "RAGContext", targets: ["RAGContext"]),
        .library(name: "RAGDocumentRuntime", targets: ["RAGDocumentRuntime"]),
        .executable(name: "coreai-chat", targets: ["coreai-chat"]),
        .library(name: "FeatureStore", targets: ["FeatureStore"]),
        .library(name: "ExtractFeature", targets: ["ExtractFeature"]),
        .library(name: "ExtractRuntime", targets: ["ExtractRuntime"]),
        .library(name: "DecideFeature", targets: ["DecideFeature"]),
        .library(name: "DecideRuntime", targets: ["DecideRuntime"]),
        .library(name: "RecipeCore", targets: ["RecipeCore"]),
        .library(name: "RecipeRuntime", targets: ["RecipeRuntime"]),
        .library(name: "RecipeFeature", targets: ["RecipeFeature"]),
        .library(name: "ConversationFeature", targets: ["ConversationFeature"]),
        .library(name: "ConversationRuntime", targets: ["ConversationRuntime"]),
    ],
    dependencies: [
        .package(path: "../Vendor/IrodoriInputKit"),
        .package(path: "../Vendor/PNGInputKit"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.4"),
        .package(url: "https://github.com/huggingface/swift-jinja.git", from: "2.5.1"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.3"),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
    ],
    targets: [
        .target(name: "ToolContract", swiftSettings: speechSettings),
        .target(name: "ToolSharingHost", dependencies: ["ToolContract"], swiftSettings: speechSettings),
        .testTarget(name: "ToolSharingHostTests", dependencies: ["ToolSharingHost"], swiftSettings: speechSettings),
        .target(
            name: "LocalToolsRuntime",
            dependencies: [
                "CoreAIBackend", "EmbeddingCore", "EmbeddingRuntime", "ModelLibraryFeature", "ModelLibraryStorage",
                "ToolContract",
            ],
            swiftSettings: speechSettings),
        .testTarget(
            name: "LocalToolsRuntimeTests", dependencies: ["LocalToolsRuntime"],
            swiftSettings: speechSettings + [.enableUpcomingFeature("MemberImportVisibility")]),
        .target(name: "ForecastFeature", dependencies: ["ChronosCore", "FeatureStore"], swiftSettings: speechSettings),
        .target(
            name: "ForecastRuntime",
            dependencies: [
                "ForecastFeature", "ChronosRuntime", "ModelLibraryFeature", "ModelLibraryRuntime", "FeatureStore",
            ],
            resources: [.copy("Resources/SeoulBike")],
            swiftSettings: speechSettings),
        .target(
            name: "ForecastUI",
            dependencies: ["ForecastFeature", "ForecastRuntime", "FeatureStore", "ModelLibraryRuntime"],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .testTarget(
            name: "ForecastFeatureTests", dependencies: ["ForecastFeature", "ChronosCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ForecastRuntimeTests",
            dependencies: [
                "ForecastRuntime", "ForecastFeature", "ChronosRuntime", "ChronosCore", "FeatureStore",
                "ModelLibraryRuntime", "ModelLibraryStorage", "ModelLibraryTransfer", "ModelLibraryFeature",
            ], swiftSettings: speechSettings),
        .testTarget(name: "ForecastUITests", dependencies: ["ForecastUI"], swiftSettings: speechSettings),
        .target(name: "ChronosFeature", dependencies: ["ChronosCore", "FeatureStore"], swiftSettings: speechSettings),
        .target(
            name: "ChronosDemoRuntime",
            dependencies: [
                "ChronosFeature", "ChronosRuntime", "ModelLibraryFeature", "ModelLibraryRuntime", "FeatureStore",
            ],
            resources: [.copy("Resources/NYCData"), .copy("Resources/NYCVerified")], swiftSettings: speechSettings),
        .target(
            name: "ChronosUI",
            dependencies: ["ChronosFeature", "ChronosDemoRuntime", "FeatureStore", "ModelLibraryRuntime"],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .testTarget(
            name: "ChronosFeatureTests", dependencies: ["ChronosFeature", "ChronosCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ChronosDemoRuntimeTests",
            dependencies: [
                "ChronosDemoRuntime", "ChronosFeature", "ChronosRuntime", "FeatureStore", "ModelLibraryRuntime",
                "ModelLibraryStorage", "ModelLibraryTransfer", "ModelLibraryTestSupport",
            ], swiftSettings: speechSettings),
        .target(name: "ChronosCore", swiftSettings: speechSettings),
        .target(name: "ChronosRuntime", dependencies: ["ChronosCore"], swiftSettings: speechSettings),
        .executableTarget(
            name: "chronos-verify", dependencies: ["ChronosCore", "ChronosRuntime"], swiftSettings: speechSettings),
        .testTarget(name: "ChronosCoreTests", dependencies: ["ChronosCore"], swiftSettings: speechSettings),
        .testTarget(
            name: "ChronosRuntimeTests", dependencies: ["ChronosCore", "ChronosRuntime"], swiftSettings: speechSettings),
        .target(
            name: "ReceiptUI", dependencies: ["ReceiptCore", "ReceiptFeature", "FeatureStore"],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .target(
            name: "ReceiptDemoRuntime",
            dependencies: ["ReceiptCore", "ReceiptFeature", "ReceiptRuntime", "ModelLibraryFeature", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ReceiptDemoRuntimeTests",
            dependencies: [
                "ReceiptDemoRuntime", "ReceiptFeature", "ReceiptCore", "FeatureStore", "ModelLibraryFeature",
                "ModelLibraryRuntime", "ModelLibraryStorage", "ModelLibraryTransfer",
            ], swiftSettings: speechSettings),
        .target(name: "ReceiptFeature", dependencies: ["ReceiptCore", "FeatureStore"], swiftSettings: speechSettings),
        .testTarget(
            name: "ReceiptFeatureTests", dependencies: ["ReceiptFeature", "ReceiptCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .target(name: "ReceiptCore", swiftSettings: speechSettings),
        .target(
            name: "ReceiptRuntime", dependencies: ["ReceiptCore", "CoreAIBackend"],
            resources: [.copy("Resources")], swiftSettings: speechSettings),
        .testTarget(
            name: "ReceiptRuntimeTests", dependencies: ["ReceiptRuntime", "ReceiptCore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ReceiptCoreTests", dependencies: ["ReceiptCore"], resources: [.copy("Fixtures")],
            swiftSettings: speechSettings),
        .target(name: "ImageGenerationCore", swiftSettings: speechSettings),
        .target(
            name: "ImageDiagnosticFeature", dependencies: ["ImageGenerationCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ImageDiagnosticTests",
            dependencies: [
                "ImageDiagnosticFeature", "ImageGenerationRuntime", "ImageGenerationCore", "ModelLibraryFeature",
                "FeatureStore",
            ], swiftSettings: speechSettings),
        .target(
            name: "ImageGenerationFeature", dependencies: ["ImageGenerationCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .target(
            name: "ImageGenerationUI",
            dependencies: [
                "ImageGenerationCore", "ImageGenerationFeature", "ImageGenerationRuntime", "FeatureStore",
                "ModelLibraryFeature", "ModelLibraryRuntime",
            ],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .testTarget(
            name: "ImageGenerationFeatureTests", dependencies: ["ImageGenerationFeature", "ImageGenerationCore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ImageGenerationInteractionTests",
            dependencies: [
                "ImageGenerationCore", "ImageGenerationFeature", "ImageGenerationRuntime", "ImageGenerationUI",
                "ModelLibraryFeature", "ModelLibraryRuntime", "ModelLibraryTestSupport", "FeatureStore",
            ],
            resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "ImageGenerationRuntime",
            dependencies: [
                "ImageGenerationCore", "ImageGenerationFeature", "ImageDiagnosticFeature", "FeatureStore",
                "ModelLibraryFeature",
                .product(name: "CImagePNG", package: "PNGInputKit"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Hub", package: "swift-transformers"),
            ], swiftSettings: speechSettings),
        .testTarget(
            name: "ImageGenerationTests",
            dependencies: [
                "ImageGenerationCore", "ImageGenerationRuntime", "ModelLibraryFeature", "ModelLibraryTestSupport",
                .product(name: "CImagePNG", package: "PNGInputKit"),
            ],
            resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "ModelLibraryUI", dependencies: ["ModelLibraryFeature", "FeatureStore"],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .target(
            name: "ModelLibraryFeature", dependencies: ["FeatureStore", "ToolContract"], swiftSettings: speechSettings),
        .testTarget(
            name: "ModelLibraryTests", dependencies: ["ModelLibraryFeature", "ModelLibraryUI", "FeatureStore"],
            resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "ModelLibraryStorage",
            dependencies: [
                "ModelLibraryFeature", "GLiNERRuntime", "EmbeddingRuntime", "ImageGenerationCore", "SpeechAssets",
            ],
            resources: [.process("Resources")], swiftSettings: speechSettings),
        .testTarget(
            name: "ModelLibraryStorageTests",
            dependencies: [
                "CoreAIBackend",
                "LocalToolsRuntime",
                "ModelLibraryStorage", "ModelLibraryFeature", "GLiNERRuntime", "EmbeddingCore", "SpeechAssets",
                "ModelLibraryTestSupport",
            ],
            resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "ModelLibraryTestSupport", dependencies: ["ModelLibraryFeature", "ModelLibraryStorage"],
            path: "Tests/ModelLibraryTestSupport", resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "ModelLibraryTransfer", dependencies: ["ModelLibraryFeature", "ModelLibraryStorage", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ModelLibraryTransferTests",
            dependencies: [
                "ModelLibraryTransfer", "ModelLibraryStorage", "ModelLibraryFeature", "FeatureStore",
                "ModelLibraryTestSupport",
            ],
            swiftSettings: speechSettings),
        .target(
            name: "ModelLibraryRuntime",
            dependencies: [
                "ModelLibraryFeature", "ModelLibraryStorage", "ModelLibraryTransfer", "ModelLibraryUI", "FeatureStore",
            ], resources: [.process("Resources")],
            swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .testTarget(
            name: "ModelLibraryRuntimeTests",
            dependencies: [
                "ModelLibraryRuntime", "ModelLibraryFeature", "ModelLibraryStorage", "ModelLibraryTransfer",
                "FeatureStore", "EmbeddingCore", "EmbeddingRuntime", "ModelLibraryTestSupport",
                "SpeechRuntime", "SpeechCore", "SpeechFeature",
                "OCRDemoRuntime", "OCRFeature", "ImageGenerationRuntime",
            ], swiftSettings: speechSettings),
        .target(
            name: "ObjectFinderFeature", dependencies: ["ObjectFinderCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .target(name: "ObjectFinderCore", swiftSettings: speechSettings),
        .target(
            name: "ObjectFinderRuntime",
            dependencies: [
                "ObjectFinderCore", "ObjectFinderFeature", "EmbeddingCore", "EmbeddingRuntime", "FeatureStore",
                "ModelLibraryFeature",
            ],
            swiftSettings: speechSettings),
        .executableTarget(
            name: "object-finder-check", dependencies: ["ObjectFinderCore", "ObjectFinderRuntime"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "ObjectFinderTests",
            dependencies: [
                "ObjectFinderCore", "ObjectFinderFeature", "ObjectFinderRuntime", "FeatureStore", "EmbeddingCore",
                "EmbeddingRuntime", "ModelLibraryFeature",
            ],
            swiftSettings: speechSettings),
        .target(name: "OCRCore", swiftSettings: speechSettings),
        .testTarget(
            name: "OCRCoreTests", dependencies: ["OCRCore"], resources: [.copy("Resources")],
            swiftSettings: speechSettings),
        .target(
            name: "OCRRuntime",
            dependencies: ["OCRCore", .product(name: "Tokenizers", package: "swift-transformers")],
            swiftSettings: speechSettings),
        .testTarget(name: "OCRRuntimeTests", dependencies: ["OCRRuntime", "OCRCore"], swiftSettings: speechSettings),
        .target(name: "OCRFeature", dependencies: ["OCRCore", "FeatureStore"], swiftSettings: speechSettings),
        .testTarget(
            name: "OCRFeatureTests", dependencies: ["OCRFeature", "OCRCore", "FeatureStore"],
            swiftSettings: speechSettings),
        .target(
            name: "OCRDemoRuntime", dependencies: ["OCRFeature", "OCRCore", "OCRRuntime", "ModelLibraryFeature"],
            swiftSettings: speechSettings
        ),
        .testTarget(
            name: "OCRDemoRuntimeTests",
            dependencies: ["OCRDemoRuntime", "OCRFeature", "OCRCore", "FeatureStore", "ModelLibraryFeature"],
            swiftSettings: speechSettings),
        .target(
            name: "OCRUI", dependencies: ["OCRFeature", "FeatureStore", "ModelLibraryFeature"],
            resources: [.process("Resources")], swiftSettings: speechSettings + [.defaultIsolation(MainActor.self)]),
        .target(name: "SpeechCore", swiftSettings: speechSettings),
        .target(
            name: "SpeechAssets", dependencies: ["SpeechCore"], resources: [.process("Resources")],
            swiftSettings: speechSettings),
        .target(name: "SpeechFeature", dependencies: ["SpeechCore", "FeatureStore"], swiftSettings: speechSettings),
        .target(
            name: "SpeechRuntime",
            dependencies: [
                "SpeechCore", "SpeechFeature", "SpeechAssets", "ModelLibraryFeature", "VoxCPMCore",
                .product(
                    name: "IrodoriInputLogic", package: "IrodoriInputKit", condition: .when(platforms: [.macOS, .iOS])),
                .product(
                    name: "IrodoriTokenizers", package: "IrodoriInputKit", condition: .when(platforms: [.macOS, .iOS])),
                .product(
                    name: "VoxCPMTokenizers", package: "IrodoriInputKit", condition: .when(platforms: [.macOS, .iOS])),
            ], swiftSettings: speechSettings),
        .testTarget(name: "SpeechCoreTests", dependencies: ["SpeechCore"], swiftSettings: speechSettings),
        .target(name: "VoxCPMCore", swiftSettings: speechSettings),
        .testTarget(
            name: "VoxCPMCoreTests", dependencies: ["VoxCPMCore"], resources: [.copy("Resources")],
            swiftSettings: speechSettings),
        .testTarget(
            name: "SpeechFeatureTests", dependencies: ["SpeechCore", "SpeechFeature", "FeatureStore"],
            swiftSettings: speechSettings),
        .testTarget(
            name: "SpeechRuntimeTests",
            dependencies: [
                "SpeechRuntime", "SpeechCore", "SpeechFeature", "FeatureStore", "SpeechAssets", "ModelLibraryFeature",
                "VoxCPMCore", .product(name: "IrodoriInputLogic", package: "IrodoriInputKit"),
                .product(name: "IrodoriTokenizers", package: "IrodoriInputKit"),
                .product(name: "VoxCPMTokenizers", package: "IrodoriInputKit"),
            ], resources: [.copy("Resources")], swiftSettings: speechSettings),
        .target(
            name: "TruckInspectionFeature", dependencies: ["TruckInspectionCore", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "TruckInspectionFeatureTests",
            dependencies: ["TruckInspectionCore", "TruckInspectionFeature", "TruckInspectionRuntime", "FeatureStore"],
            resources: [.process("Resources")], swiftSettings: approachableConcurrency),
        .target(name: "TruckInspectionCore", swiftSettings: approachableConcurrency),
        .target(
            name: "TruckInspectionRuntime",
            dependencies: ["TruckInspectionCore", "TruckInspectionFeature", "GLiNERRuntime"],
            resources: [.process("Resources")],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "TruckInspectionCoreTests", dependencies: ["TruckInspectionCore", "TruckInspectionRuntime"],
            resources: [.process("Resources")], swiftSettings: approachableConcurrency),
        .target(name: "ImageSearchFeature", dependencies: ["FeatureStore"], swiftSettings: approachableConcurrency),
        .target(
            name: "ImageSearchRuntime", dependencies: ["ImageSearchFeature", "EmbeddingCore", "EmbeddingRuntime"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "ImageSearchTests", dependencies: ["ImageSearchFeature", "ImageSearchRuntime", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .target(name: "SpokenSearchFeature", dependencies: ["FeatureStore"], swiftSettings: speechSettings),
        .target(
            name: "SpokenSearchRuntime",
            dependencies: [
                "SpokenSearchFeature", "FeatureStore", "SpeechRuntime", "EmbeddingCore", "EmbeddingRuntime",
            ],
            swiftSettings: speechSettings),
        .testTarget(
            name: "SpokenSearchTests",
            dependencies: [
                "SpokenSearchFeature", "SpokenSearchRuntime", "FeatureStore", "SpeechRuntime", "EmbeddingCore",
                "EmbeddingRuntime",
            ],
            resources: [.process("Resources")], swiftSettings: speechSettings),
        .target(name: "VideoSearchFeature", dependencies: ["FeatureStore"], swiftSettings: approachableConcurrency),
        .target(
            name: "VideoSearchRuntime",
            dependencies: ["VideoSearchFeature", "EmbeddingCore", "EmbeddingRuntime", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "VideoSearchTests", dependencies: ["VideoSearchFeature", "VideoSearchRuntime", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .target(name: "EmbeddingCore", swiftSettings: approachableConcurrency),
        .target(
            name: "EmbeddingRuntime",
            dependencies: [
                "EmbeddingCore", .product(name: "Hub", package: "swift-transformers"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ], swiftSettings: approachableConcurrency),
        .executableTarget(
            name: "embedding-verify", dependencies: ["EmbeddingCore", "EmbeddingRuntime"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "EmbeddingCoreTests", dependencies: ["EmbeddingCore"], swiftSettings: approachableConcurrency),
        .testTarget(
            name: "EmbeddingRuntimeTests", dependencies: ["EmbeddingCore", "EmbeddingRuntime"],
            resources: [.copy("Fixtures")], swiftSettings: approachableConcurrency),
        .target(
            name: "CoreAIBackend",
            dependencies: [
                .product(name: "Hub", package: "swift-transformers"),
                .product(name: "Tokenizers", package: "swift-transformers"),
                .product(name: "Jinja", package: "swift-jinja"),
            ],
            resources: [.process("Resources")]
        ),
        .target(name: "RAGContext"),
        .target(
            name: "RAGDocumentRuntime",
            dependencies: [
                "RAGContext", .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "Markdown", package: "swift-markdown"),
            ],
            swiftSettings: speechSettings),
        .testTarget(
            name: "RAGDocumentRuntimeTests", dependencies: ["RAGDocumentRuntime", "RAGContext"],
            swiftSettings: speechSettings),
        .target(
            name: "ProductFeature", dependencies: ["ProductCore", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "ProductFeatureTests", dependencies: ["ProductFeature", "ProductCore", "ProductRuntime"],
            swiftSettings: approachableConcurrency),
        .target(name: "ProductCore", swiftSettings: approachableConcurrency),
        .target(
            name: "ProductRuntime",
            dependencies: [
                "ProductCore", "ProductFeature", "GLiNERCore", "GLiNERRuntime", "ModelLibraryFeature", "FeatureStore",
            ],
            resources: [.process("Resources")], swiftSettings: approachableConcurrency),
        .testTarget(name: "ProductCoreTests", dependencies: ["ProductCore"], swiftSettings: approachableConcurrency),
        .testTarget(
            name: "ProductRuntimeTests", dependencies: ["ProductRuntime", "ProductCore"],
            swiftSettings: approachableConcurrency),
        .target(name: "RecipeCore", swiftSettings: approachableConcurrency),
        .target(
            name: "RecipeFeature", dependencies: ["FeatureStore", "RecipeCore"], swiftSettings: approachableConcurrency),
        .target(
            name: "RecipeRuntime", dependencies: ["RecipeCore", "RecipeFeature", "CoreAIBackend"],
            resources: [.process("Resources")],
            swiftSettings: approachableConcurrency
        ),
        .target(name: "DecideFeature", dependencies: ["FeatureStore"], swiftSettings: approachableConcurrency),
        .target(
            name: "DecideRuntime", dependencies: ["DecideFeature", "CoreAIBackend"],
            swiftSettings: approachableConcurrency
        ),
        .target(name: "FeatureStore", swiftSettings: approachableConcurrency),
        .target(name: "ConversationFeature", dependencies: ["FeatureStore"], swiftSettings: approachableConcurrency),
        .target(
            name: "ConversationRuntime", dependencies: ["ConversationFeature"],
            swiftSettings: [.swiftLanguageMode(.v6)] + approachableConcurrency),
        .testTarget(
            name: "ConversationRuntimeTests",
            dependencies: ["ConversationRuntime", "ConversationFeature", "FeatureStore"],
            swiftSettings: [.swiftLanguageMode(.v6)] + approachableConcurrency),
        .target(name: "GLiNERCore", resources: [.process("Resources")], swiftSettings: approachableConcurrency),
        .target(
            name: "ExtractFeature",
            dependencies: ["FeatureStore", "GLiNERCore"],
            swiftSettings: approachableConcurrency
        ),
        .target(
            name: "ExtractRuntime", dependencies: ["ExtractFeature", "GLiNERCore"],
            swiftSettings: approachableConcurrency),
        .target(
            name: "GLiNERRuntime",
            dependencies: [
                "GLiNERCore",
                .product(name: "Hub", package: "swift-transformers"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            swiftSettings: approachableConcurrency
        ),
        .executableTarget(
            name: "coreai-chat",
            dependencies: ["CoreAIBackend"]
        ),
        .testTarget(
            name: "CoreAIBackendTests",
            dependencies: [
                "CoreAIBackend",
                .product(name: "Jinja", package: "swift-jinja"),
            ],
            resources: [.copy("Fixtures"), .copy("Resources")]
        ),
        .testTarget(name: "RAGContextTests", dependencies: ["RAGContext"]),
        .testTarget(name: "RecipeCoreTests", dependencies: ["RecipeCore"], swiftSettings: approachableConcurrency),
        .testTarget(
            name: "RecipeFeatureTests", dependencies: ["RecipeFeature", "RecipeCore", "FeatureStore"],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "RecipeRuntimeTests", dependencies: ["RecipeRuntime", "RecipeCore", "RecipeFeature", "FeatureStore"],
            resources: [.process("Resources")],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "DecideFeatureTests", dependencies: ["DecideFeature", "FeatureStore"],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "DecideRuntimeTests", dependencies: ["DecideRuntime", "DecideFeature", "FeatureStore"],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(name: "FeatureStoreTests", dependencies: ["FeatureStore"], swiftSettings: approachableConcurrency),
        .testTarget(
            name: "ConversationFeatureTests", dependencies: ["ConversationFeature", "FeatureStore"],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "GLiNERCoreTests",
            dependencies: ["GLiNERCore"],
            resources: [.copy("Resources")],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "ExtractFeatureTests",
            dependencies: ["ExtractFeature", "ExtractRuntime", "FeatureStore", "GLiNERCore"],
            resources: [.copy("Resources")],
            swiftSettings: approachableConcurrency
        ),
        .testTarget(
            name: "GLiNERRuntimeTests",
            dependencies: ["GLiNERCore", "GLiNERRuntime"],
            swiftSettings: approachableConcurrency
        ),
    ]
)
