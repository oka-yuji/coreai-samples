public struct MuseAnswer: Equatable, Sendable {
    public let text: String
    public let inputCount: Int
    public let outputCount: Int

    public init(text: String, inputCount: Int, outputCount: Int) {
        self.text = text
        self.inputCount = inputCount
        self.outputCount = outputCount
    }
}
