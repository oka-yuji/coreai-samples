import Foundation

public enum InferenceResult: Codable, Equatable, Sendable {
    case capabilities(InferenceCapabilities)
    case partial(text: String)
    case answer(text: String, inputTokens: Int, generatedTokens: Int)
    case proposal(InferenceProposal)
    case embedding(model: String, purpose: EmbeddingPurpose, vector: [Float])
    case failure(InferenceFailure)

    public var isFinal: Bool {
        if case .partial = self { return false }
        return true
    }

    package func isValid(for operation: InferenceOperation) -> Bool {
        switch (self, operation) {
        case (.failure, _): return true
        case (.capabilities(let value), .capabilities):
            return value == InferenceCapabilities(chatModel: value.chatModel, embeddingModels: value.embeddingModels)
        case (.partial(let text), .chat): return InferenceRequest.validText(text)
        case (.answer(let text, let input, let output), .chat(_, _, _, _, let limit)):
            return InferenceRequest.validText(text) && (1...(32_768 - limit)).contains(input)
                && (1...limit).contains(output)
        case (.proposal(let proposal), .propose(_, _, let sources, _, _)):
            return proposal.isValid(for: sources)
        case (.embedding(let model, let purpose, let values), .embed(let requested, let role, _)):
            return model == requested && purpose == role && values.count == 768 && values.allSatisfy(\.isFinite)
                && abs(values.reduce(0.0) { $0 + Double($1) * Double($1) } - 1) <= 0.0021
        default: return false
        }
    }
}
