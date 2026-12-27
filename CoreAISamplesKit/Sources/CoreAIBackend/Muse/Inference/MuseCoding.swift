protocol MuseCoding: Sendable {
    func encode(history: [MuseTurn], prompt: String, effort: MuseEffort, date: String) throws -> [Int32]
    func append(_ token: Int32, to bytes: inout [UInt8]) throws
    func answer(tokens: [Int32], stop: Int32) throws -> String
}

extension MuseCodec: MuseCoding {}
