public enum InferenceOperation: Codable, Equatable, Sendable {
    case capabilities
    case chat(
        model: String, prompt: String, history: [InferenceTurn] = [], effort: InferenceEffort = .xhigh,
        limit: Int = 4096)
    case propose(
        model: String, goal: String, observations: [String: String], effort: InferenceEffort = .xhigh, limit: Int = 4096
    )
    case embed(model: String, purpose: EmbeddingPurpose, text: String)
}
