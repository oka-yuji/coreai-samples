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

    package init(chatModel: String?, embeddingModels: [String]) {
        operations = ["capabilities", "chat", "propose", "embed"]
        self.chatModel = chatModel
        self.embeddingModels = embeddingModels
        contextTokens = 32_768
        maximumGeneration = 4096
        inputBytes = 65_536
        embeddingBytes = ToolText.byteLimit
        embeddingTokens = 128
        dimensions = 768
        normalization = "l2"
        efforts = InferenceEffort.allCases
        streamsAnswers = true
        maximumSeconds = 1800
    }
}
