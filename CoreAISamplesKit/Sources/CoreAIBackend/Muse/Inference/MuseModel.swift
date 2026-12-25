protocol MuseModel: Sendable {
    func makeState(capacity: Int) throws -> any MuseDecoding
}
