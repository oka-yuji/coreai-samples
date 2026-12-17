struct CATRequest: Encodable {
    let version = 1
    let operation: String
    let text: String
}
