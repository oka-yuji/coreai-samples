import CoreAI
import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseContinuationTests {
    private let first = UUID()
    private let next = UUID()

    private func session(_ window: MuseContextWindow = .maximum) -> MuseSession {
        MuseSession(
            bundle: URL(filePath: "/fixture/muse"), contextWindow: window,
            loadCodec: { _ in
                MuseInferenceCodecFake { _, prompt, _, _ in
                    guard let size = Int(prompt) else { throw MuseInferenceError.invalidRequest }
                    var tokens = Array(repeating: Int32(5), count: abs(size))
                    if size < 0 { tokens[4000] = 6 }
                    return tokens
                }
            }, loadModel: { _ in MuseContinuationFake() })
    }

    private func read(
        _ session: MuseSession, _ prompt: String, link: MuseContinuation?, history: Bool = true, date: String = "day",
        effort: MuseEffort = .xhigh, cancel: Bool = false
    ) async throws -> Int {
        let initial = Mutex<Int?>(nil)
        let answer = try await session.respond(
            history: history ? [MuseTurn(user: "one", assistant: "answer")] : [],
            prompt: prompt, effort: effort, date: date, limit: 4096, continuation: link,
            inputProgress: { event in
                guard case .reading(let position, _) = event else { return }
                initial.withLock { if $0 == nil { $0 = position } }
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
            })
        #expect(answer.inputCount == abs(Int(prompt) ?? 0))
        #expect(answer.text == "answer")
        return try #require(initial.withLock { $0 })
    }

    @Test("Only the immediate continuation of the same prefix starts at a saved window")
    func matching() async throws {
        let model = session()
        let initial = MuseContinuation(retain: first)
        let follow = MuseContinuation(retain: next, previous: first)
        #expect(try await read(model, "28033", link: initial, history: false) == 0)
        #expect(try await read(model, "28088", link: follow) == 26624)
        #expect(try await read(model, "28100", link: MuseContinuation(retain: UUID(), previous: next)) == 26624)
        #expect(try await read(model, "28150", link: follow) == 0)
        await model.close()
    }

    @Test("Changing request identity or execution conditions forces a cold read")
    func mismatch() async throws {
        let initial = MuseContinuation(retain: first)
        let follow = MuseContinuation(retain: next, previous: first)
        for change in ["prefix", "date", "effort", "capacity", "missing", "history", "key", "window", "repeated"] {
            let model = session(change == "window" ? .standard : .maximum)
            _ = try await read(model, "28033", link: initial)
            let key = change == "key" ? MuseContinuation(retain: next) : follow
            let prompt = ["prefix": "-28088", "capacity": "32000", "repeated": "28033"][change] ?? "28088"
            let position = try await read(
                model, prompt, link: change == "missing" ? nil : key, history: change != "history",
                date: change == "date" ? "tomorrow" : "day", effort: change == "effort" ? .low : .xhigh)
            #expect(position == 0)
            await model.close()
        }
    }

    @Test("Cancellation, encoding errors and close invalidate the retained calculation")
    func failures() async throws {
        for cancel in [true, false] {
            let model = session()
            let link = MuseContinuation(retain: next, previous: first)
            _ = try await read(model, "28033", link: MuseContinuation(retain: first))
            if cancel {
                let task = Task { try await read(model, "28088", link: link, cancel: true) }
                await #expect(throws: CancellationError.self) { try await task.value }
            } else {
                await #expect(throws: MuseInferenceError.invalidRequest) {
                    _ = try await read(model, "invalid", link: link)
                }
            }
            #expect(try await read(model, "28088", link: link) == 0)
            await model.close()
            await #expect(throws: MuseInferenceError.closed) {
                _ = try await read(model, "28100", link: link)
            }
        }
    }
}
