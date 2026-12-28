import Foundation
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseEndTests {
    @Test("At the limit, only a suffix of at least 1024 identical predictions indicates repetition")
    func threshold() {
        let suffix = [Int32](repeating: 31, count: 1023)
        #expect(MuseGenerationEnd.exhausted(suffix) == .incompleteResponse)
        #expect(MuseGenerationEnd.exhausted([91] + suffix) == .incompleteResponse)
        #expect(MuseGenerationEnd.exhausted([91, 31] + suffix) == .repeatedPrediction)
        #expect(MuseGenerationEnd.exhausted(suffix + [31, 32]) == .incompleteResponse)
    }

    @Test("A valid repeating reply stops normally and is distinct from an empty or malformed response")
    func response() throws {
        let body = [Int32](repeating: 33, count: 1024)
        let tokens = MuseFormat.recipient + body
        let expected = String(repeating: "x", count: 1024)
        let answer = try MuseFormat.answer(tokens: tokens, stop: 200008) { _ in expected }
        #expect(answer == expected)
        #expect(throws: MuseInferenceError.emptyAnswer) {
            try MuseFormat.answer(tokens: tokens, stop: 200008) { _ in " " }
        }
        #expect(throws: MuseInferenceError.invalidPrediction) {
            try MuseFormat.answer(tokens: [1, 2], stop: 200008) { _ in "x" }
        }
    }

    @Test("An unfinished turn is not retried and the next request can answer normally")
    func recover() async throws {
        let model = MuseEndModel()
        let session = MuseSession(
            bundle: URL(filePath: "/fixture/muse"), loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in model })
        await #expect(throws: MuseInferenceError.repeatedPrediction) {
            try await session.respond(history: [], prompt: "one", effort: .xhigh, date: "2026-12-28", limit: 1024)
        }
        #expect(model.calls.withLock { $0 } == 1)
        let next = try await session.respond(history: [], prompt: "two", effort: .xhigh, date: "2026-12-28", limit: 2)
        #expect(next.text == "answer")
        #expect(model.calls.withLock { $0 } == 2)
        await session.close()
    }
}
