import Testing

@testable import CoreAIBackend

struct MuseInferenceModelFake: MuseModel, MuseDecoding {
    let output: [Int32]
    let capacity: Int
    let onCall: @Sendable ([Int32], Int, Bool) async throws -> Void
    private var cursor = 0

    init(
        output: [Int32] = [42, 200008], capacity: Int = 8192,
        onCall: @escaping @Sendable ([Int32], Int, Bool) async throws -> Void = { _, _, _ in }
    ) {
        self.output = output
        self.capacity = capacity
        self.onCall = onCall
    }

    func makeState(capacity: Int) throws -> any MuseDecoding {
        #expect(capacity == self.capacity)
        return self
    }

    mutating func evaluate(_ ids: ArraySlice<Int32>, endingAt end: Int, prefill: Bool) async throws -> Int32? {
        try await onCall(Array(ids), end, prefill)
        if prefill { return nil }
        guard cursor < output.count else { throw MuseInferenceError.invalidModel }
        defer { cursor += 1 }
        return output[cursor]
    }
}
