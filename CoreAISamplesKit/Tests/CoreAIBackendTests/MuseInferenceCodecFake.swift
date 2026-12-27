@testable import CoreAIBackend

struct MuseInferenceCodecFake: MuseCoding {
    private let expected: [Int32]
    let input: @Sendable ([MuseTurn], String, MuseEffort, String) throws -> [Int32]

    init(
        expected: [Int32] = [42],
        _ input: @escaping @Sendable ([MuseTurn], String, MuseEffort, String) throws -> [Int32] = { _, _, _, _ in [3] }
    ) {
        self.expected = expected
        self.input = input
    }

    func encode(history: [MuseTurn], prompt: String, effort: MuseEffort, date: String) throws -> [Int32] {
        try input(history, prompt, effort, date)
    }

    func append(_ token: Int32, to bytes: inout [UInt8]) throws {
        guard let byte = UInt8(exactly: token) else { throw MuseInferenceError.invalidPrediction }
        bytes.append(byte)
    }

    func answer(tokens: [Int32], stop: Int32) throws -> String {
        guard tokens == expected, stop == 200008 || stop == 200001 else { throw MuseInferenceError.invalidPrediction }
        return "answer"
    }
}
