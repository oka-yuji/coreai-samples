import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseInferenceTests {
    private static let fixture = URL(filePath: "/fixture/muse")

    private static func question(_ session: MuseSession, limit: Int = 2) async throws -> MuseAnswer {
        try await session.respond(history: [], prompt: "question", effort: .low, date: "2026-12-22", limit: limit)
    }

    @Test("Each turn starts fresh and keeps its last input token for the single-position graph")
    func schedule() async throws {
        let calls = Mutex<[Int]>([])
        let loads = Mutex(0)
        let codec = MuseInferenceCodecFake { history, prompt, effort, date in
            if history.isEmpty {
                #expect(prompt == "question")
                #expect(effort == .low)
                #expect(date == "2026-12-22")
                return [100]
            }
            #expect(history == [MuseTurn(user: "question", assistant: "answer")])
            #expect(prompt == "follow-up")
            #expect(effort == .high)
            #expect(date == "2026-12-23")
            return Array(Int32(0)..<2050)
        }
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in codec },
            loadModel: { _ in
                loads.withLock { $0 += 1 }
                return MuseInferenceModelFake(output: [42, 200001]) { ids, end, prefill in
                    calls.withLock { $0.append(end) }
                    if prefill {
                        #expect((1...128).contains(ids.count))
                        #expect((end - ids.count) % 2048 + ids.count <= 2048)
                        #expect(ids == Array(Int32(end - ids.count)..<Int32(end)))
                    } else {
                        let expected: Int32 = end == 1 ? 100 : (end == 2050 ? 2049 : 42)
                        #expect(ids == [expected])
                    }
                }
            })
        let first = try await Self.question(session)
        #expect(first == MuseAnswer(text: "answer", inputCount: 1, outputCount: 1))
        let next = try await session.respond(
            history: [MuseTurn(user: "question", assistant: first.text)], prompt: "follow-up",
            effort: .high, date: "2026-12-23", limit: 5)
        #expect(next == MuseAnswer(text: "answer", inputCount: 2050, outputCount: 1))
        let expected = [1, 2] + Array(stride(from: 128, through: 2048, by: 128)) + [2049, 2050, 2051]
        #expect(calls.withLock { $0 } == expected)
        #expect(loads.withLock { $0 } == 1)
        await session.close()
    }

    @Test("An excessive context and non-text inputs are rejected before specialization")
    func limits() async throws {
        let calls = Mutex(0)
        let codec = MuseInferenceCodecFake { _, prompt, _, _ in
            if prompt == "overflow" { return [Int32](repeating: 1, count: 28_673) }
            if prompt == "boundary" { return [Int32](repeating: 1, count: 28_672) }
            return [200091]
        }
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in codec },
            loadModel: { _ in
                calls.withLock { $0 += 1 }
                return MuseInferenceModelFake(capacity: 32_768)
            })
        for limit in [0, 4097] {
            await #expect(throws: MuseInferenceError.invalidLimit) { try await Self.question(session, limit: limit) }
        }
        await #expect(throws: MuseInferenceError.invalidRequest) { try await Self.question(session) }
        await #expect(throws: MuseInferenceError.contextExceeded) {
            try await session.respond(history: [], prompt: "overflow", effort: .low, date: "2026-12-22", limit: 4096)
        }
        #expect(calls.withLock { $0 } == 0)
        let answer = try await session.respond(
            history: [], prompt: "boundary", effort: .low, date: "2026-12-22", limit: 4096)
        #expect(answer.inputCount == 28_672)
        #expect(calls.withLock { $0 } == 1)
        await session.close()
    }

    @Test("Exhausting the generation budget withholds the reply and the next turn is clean")
    func limitAndRetry() async throws {
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in MuseInferenceModelFake() })
        await #expect(throws: MuseInferenceError.incompleteResponse) { try await Self.question(session, limit: 1) }
        let retry = try await Self.question(session)
        #expect(retry.text == "answer")
        await session.close()
    }

    @Test("An invalid prediction is never fed back and the next attempt reloads the model")
    func predictionAndRetry() async throws {
        let attempts = Mutex(0)
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in
                let count = attempts.withLock {
                    $0 += 1
                    return $0
                }
                return MuseInferenceModelFake(output: count == 1 ? [200092] : [42, 200008])
            })
        await #expect(throws: MuseInferenceError.invalidPrediction) { try await Self.question(session) }
        let retry = try await Self.question(session)
        #expect(retry.text == "answer")
        #expect(attempts.withLock { $0 } == 2)
        await session.close()
    }

    @Test("Greedy selection keeps the first maximum and refuses all nonfinite scores")
    func greedy() throws {
        let pairs: [Float16] = [-1, 2, 2]
        let selected = try pairs.withUnsafeBufferPointer { try MuseSelection.greedy($0) }
        #expect(selected == 1)
        for value in [Float16.nan, .infinity, -.infinity] {
            #expect(throws: MuseInferenceError.invalidPrediction) {
                try [0, value].withUnsafeBufferPointer { try MuseSelection.greedy($0) }
            }
        }
    }
}
