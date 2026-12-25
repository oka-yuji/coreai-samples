struct MuseFormatReference: Decodable {
    let history: [[String: String]]
    let prompt: String
    let effort: String
    let date: String
    let ids: [Int32]
}
