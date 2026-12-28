public enum InferenceOperation: Codable, Equatable, Sendable {
    case capabilities
    case extendedCapabilities(model: String)
    case prefixCapabilities(model: String)
    case extendedChat(
        model: String, prompt: String, history: [InferenceTurn] = [], effort: InferenceEffort = .xhigh,
        limit: Int = 4096)
    case chat(
        model: String, prompt: String, history: [InferenceTurn] = [], effort: InferenceEffort = .xhigh,
        limit: Int = 4096)
    case propose(
        model: String, goal: String, observations: [String: String], effort: InferenceEffort = .xhigh, limit: Int = 4096
    )
    case embed(model: String, purpose: EmbeddingPurpose, text: String)

    package var isExtendedChat: Bool {
        if case .extendedChat = self { return true }
        return false
    }

    package var requestBytes: Int {
        isExtendedChat ? InferenceJSON.extendedBytes : InferenceJSON.maximumBytes
    }
}
