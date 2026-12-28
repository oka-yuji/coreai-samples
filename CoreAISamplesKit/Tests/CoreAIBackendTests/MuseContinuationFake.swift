import Testing

@testable import CoreAIBackend

struct MuseContinuationFake: MuseModel, MuseDecoding {
    private var count = 0
    private var saved = 0
    private var generated = false

    func makeState(capacity: Int) throws -> any MuseDecoding { self }

    mutating func preserve() -> Bool {
        saved = count
        return true
    }

    mutating func rewind(to position: Int) -> Bool {
        guard saved == position else { return false }
        count = saved
        generated = false
        return true
    }

    mutating func evaluate(_ ids: ArraySlice<Int32>, endingAt end: Int, prefill: Bool) async throws -> Int32? {
        #expect(end == count + ids.count)
        count = end
        if prefill { return nil }
        if generated { return 200008 }
        generated = true
        return 42
    }
}
