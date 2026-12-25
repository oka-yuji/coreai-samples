public struct MuseExchange: Equatable, Sendable {
    public let question: String
    public let answer: String
    public let outputCount: Int

    public init(question: String, answer: String, outputCount: Int) {
        self.question = question
        self.answer = answer
        self.outputCount = outputCount
    }
}
