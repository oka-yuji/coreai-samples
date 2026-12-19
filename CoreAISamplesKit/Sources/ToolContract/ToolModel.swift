package enum ToolModel: String, Sendable, CaseIterable {
    case qwen = "qwen3.8-27b"
    case jev = "jev-27b"
    case embedding = "embeddinggemma2"

    package var name: String {
        switch self {
        case .qwen: "Qwen3.8 27B"
        case .jev: "JEV-27B"
        case .embedding: "EmbeddingGemma 2"
        }
    }
}
