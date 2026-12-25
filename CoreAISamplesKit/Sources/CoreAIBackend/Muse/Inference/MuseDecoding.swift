protocol MuseDecoding: Sendable {
    mutating func evaluate(_ ids: ArraySlice<Int32>, endingAt end: Int, prefill: Bool) async throws -> Int32?
}
