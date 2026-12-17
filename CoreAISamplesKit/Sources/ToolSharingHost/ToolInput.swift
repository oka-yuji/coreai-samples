struct ToolInput: Decodable, Sendable {
    let version: Int
    let operation: String
    let text: String
}
