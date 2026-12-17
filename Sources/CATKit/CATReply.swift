struct CATReply: Decodable {
    let version: Int
    let status: String
    let value: String?
    let vector: [Float]?
}
