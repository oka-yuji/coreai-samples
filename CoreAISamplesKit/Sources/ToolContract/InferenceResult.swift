import Foundation

public enum InferenceResult: Codable, Equatable, Sendable {
    case capabilities(InferenceCapabilities)
    case partial(text: String)
    case progress(phase: InferencePhase, processed: Int? = nil, total: Int? = nil)
    case answer(text: String, inputTokens: Int, generatedTokens: Int)
    case proposal(InferenceProposal)
    case embedding(model: String, purpose: EmbeddingPurpose, vector: [Float])
    case failure(InferenceFailure)

    public var isFinal: Bool {
        if case .partial = self { return false }
        if case .progress = self { return false }
        return true
    }

    package func isValid(for operation: InferenceOperation) -> Bool {
        switch (self, operation) {
        case (.failure, _): return true
        case (.capabilities(let value), .capabilities):
            return value == InferenceCapabilities(chatModel: value.chatModel, embeddingModels: value.embeddingModels)
        case (.capabilities(let value), .prefixCapabilities(let key)):
            return value
                == InferenceCapabilities(
                    chatModel: key, embeddingModels: value.embeddingModels, extended: true, prefix: true)
        case (.capabilities(let value), .extendedCapabilities(let key)):
            return value
                == InferenceCapabilities(chatModel: key, embeddingModels: value.embeddingModels, extended: true)
        case (.partial(let text), .chat), (.partial(let text), .extendedChat):
            return InferenceRequest.validText(text)
        case (.progress(let phase, let done, let total), .extendedChat(_, _, _, _, let limit)):
            guard (1...4096).contains(limit) else { return false }
            if phase != .reading { return done == nil && total == nil }
            guard let done, let total else { return false }
            return (1...(InferenceCapabilities.extendedTokens - limit)).contains(total) && (0...total).contains(done)
        case (.answer(let text, let input, let output), .extendedChat(_, _, _, _, let limit)):
            guard (1...4096).contains(limit) else { return false }
            return InferenceRequest.validText(text)
                && (1...(InferenceCapabilities.extendedTokens - limit)).contains(input)
                && (1...limit).contains(output)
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
