public struct InferenceCapabilities: Codable, Equatable, Sendable {
    public let operations: [String]
    public let chatModel: String?
    public let embeddingModels: [String]
    public let contextTokens: Int
    public let maximumGeneration: Int
    public let inputBytes: Int
    public let embeddingBytes: Int
    public let embeddingTokens: Int
    public let dimensions: Int
    public let normalization: String
    public let efforts: [InferenceEffort]
    public let streamsAnswers: Bool
    public let maximumSeconds: Int

    public let maximumJSONBytes: Int?

    package static let extendedTokens = 1_048_576
    package static let extendedTextBytes = 8 * 1024 * 1024
    package static let extendedSeconds = 10_800

    package init(chatModel: String?, embeddingModels: [String], extended: Bool = false, prefix: Bool = false) {
        operations =
            ["capabilities", "chat", "propose", "embed"]
            + (extended ? ["extendedCapabilities", "extendedChat"] : [])
            + (extended && prefix ? ["prefixCapabilities"] : [])
        maximumJSONBytes = extended ? InferenceJSON.extendedBytes : nil
        self.chatModel = chatModel
        self.embeddingModels = embeddingModels
        contextTokens = extended ? Self.extendedTokens : 32_768
        maximumGeneration = 4096
        inputBytes = extended ? Self.extendedTextBytes : 65_536
        embeddingBytes = ToolText.byteLimit
        embeddingTokens = 128
        dimensions = 768
        normalization = "l2"
        efforts = InferenceEffort.allCases
        streamsAnswers = true
        maximumSeconds = extended ? Self.extendedSeconds : 1800
    }
}
