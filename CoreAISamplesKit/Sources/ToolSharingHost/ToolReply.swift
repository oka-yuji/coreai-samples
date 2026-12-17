struct ToolReply: Encodable {
    let version = 1
    let status: String
    let value: String?
    let vector: [Float]?
}
