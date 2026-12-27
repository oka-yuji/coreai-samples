import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseInputProgressTests {
    private static func session(count: Int) -> MuseSession {
        MuseSession(
            bundle: URL(filePath: "/fixture/muse"),
            loadCodec: { _ in MuseInferenceCodecFake { _, _, _, _ in Array(repeating: 1, count: count) } },
            loadModel: { _ in MuseInferenceModelFake() })
    }

    @Test("Read positions increase monotonically and generation waits for the last input")
    func positions() async throws {
        let session = Self.session(count: 4100)
        let seen = Mutex<[MuseInputProgress]>([])
        let answer = try await session.respond(
            history: [], prompt: "one", effort: .xhigh, date: "2026-12-28", limit: 4,
            inputProgress: { event in seen.withLock { $0.append(event) } })
        let expected: [MuseInputProgress] = [
            .preparing, .reading(processed: 0, total: 4100), .reading(processed: 2048, total: 4100),
            .reading(processed: 4096, total: 4100), .reading(processed: 4099, total: 4100),
            .reading(processed: 4100, total: 4100), .generating,
        ]
        #expect(seen.withLock { $0 } == expected)
        #expect(answer.inputCount == 4100)
        await session.close()
    }

    @Test("Cancelling before the first reply stops progress and leaves the next turn clean")
    func cancel() async throws {
        let session = Self.session(count: 4200)
        let seen = Mutex<[MuseInputProgress]>([])
        let task = Task {
            try await session.respond(
                history: [], prompt: "cancel", effort: .xhigh, date: "2026-12-28", limit: 4,
                inputProgress: { event in
                    seen.withLock { $0.append(event) }
                    if event == .reading(processed: 2048, total: 4200) { withUnsafeCurrentTask { $0?.cancel() } }
                })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let next = try await session.respond(history: [], prompt: "next", effort: .low, date: "2026-12-28", limit: 4)
        #expect(next.text == "answer")
        #expect(seen.withLock { $0.last } == .reading(processed: 2048, total: 4200))
        await session.close()
    }

    @Test("Rejected input never reports completed reading and ordinary chat stops normally")
    func reject() async throws {
        let session = Self.session(count: 32_768)
        let seen = Mutex<[MuseInputProgress]>([])
        await #expect(throws: MuseInferenceError.contextExceeded) {
            try await session.respond(
                history: [], prompt: "overflow", effort: .low, date: "2026-12-28", limit: 2,
                inputProgress: { event in seen.withLock { $0.append(event) } })
        }
        #expect(seen.withLock { $0 } == [.preparing])
        await session.close()
    }

    @Test("Partial answers follow the last input evaluation without changing the final answer")
    func combined() async throws {
        let tokens = MuseFormat.recipient + "answer".utf8.map(Int32.init)
        let events = Mutex<[String]>([])
        let session = MuseSession(
            bundle: URL(filePath: "/fixture/muse"),
            loadCodec: { _ in MuseInferenceCodecFake(expected: tokens) },
            loadModel: { _ in
                MuseInferenceModelFake(output: tokens + [200008]) { _, end, _ in
                    if end == 1 { events.withLock { $0.append("evaluated") } }
                }
            })
        let answer = try await session.respond(
            history: [], prompt: "input", effort: .xhigh, date: "2026-12-28", limit: 16,
            inputProgress: { stage in
                if stage == .reading(processed: 1, total: 1) { events.withLock { $0.append("read") } }
                if stage == .generating { events.withLock { $0.append("generating") } }
            },
            progress: { value in events.withLock { $0.append(value) } })
        #expect(
            events.withLock { $0 } == ["evaluated", "read", "generating", "a", "an", "ans", "answ", "answe", "answer"])
        #expect(answer.text == "answer")
        await session.close()
    }
}
