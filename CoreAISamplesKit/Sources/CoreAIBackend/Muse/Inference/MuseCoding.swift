protocol MuseCoding: Sendable {
    func encode(history: [MuseTurn], prompt: String, effort: MuseEffort, date: String) throws -> [Int32]
    func answer(tokens: [Int32], stop: Int32) throws -> String
}

extension MuseCodec: MuseCoding {}
