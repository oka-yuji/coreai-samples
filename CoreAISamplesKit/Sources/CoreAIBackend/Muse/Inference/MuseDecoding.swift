protocol MuseDecoding: Sendable {
    mutating func preserve() -> Bool
    mutating func rewind(to position: Int) -> Bool
    mutating func evaluate(_ ids: ArraySlice<Int32>, endingAt end: Int, prefill: Bool) async throws -> Int32?
}

extension MuseDecoding {
    mutating func preserve() -> Bool { false }
    mutating func rewind(to position: Int) -> Bool { false }
}
