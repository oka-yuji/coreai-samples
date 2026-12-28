import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseContextTests {
    private static let bundle = URL(filePath: "/fixture/muse")

    @Test(
        "A rejected request leaves the full window available for the next turn",
        arguments: [MuseContextWindow.standard, .expanded, .maximum])
    func fullWindow(window: MuseContextWindow) async throws {
        let count = window.rawValue - 4096
        let input = (0...count).map { Int32($0 % 10_000) }
        let loads = Mutex(0)
        let processed = Mutex(0)
        let codec = MuseInferenceCodecFake { _, prompt, _, _ in
            prompt == "too long" ? input : Array(input.dropLast())
        }
        let session = MuseSession(
            bundle: Self.bundle, contextWindow: window, loadCodec: { _ in codec },
            loadModel: { _ in
                loads.withLock { $0 += 1 }
                return MuseInferenceModelFake(capacity: window.rawValue) { ids, end, prefill in
                    let start = processed.withLock { index in
                        defer { index += ids.count }
                        return index
                    }
                    #expect(end == start + ids.count)
                    if prefill {
                        try #require(end < count)
                        #expect(ids.elementsEqual(input[start..<end]))
                        #expect(start / 2048 == (end - 1) / 2048)
                        #expect(end * 32 * ids.count <= Int(Int32.max))
                    } else {
                        #expect(ids == [end == count ? input[count - 1] : 42])
                    }
                }
            })
        await #expect(throws: MuseInferenceError.contextExceeded) {
            try await session.respond(history: [], prompt: "too long", effort: .xhigh, date: "2026-12-28", limit: 4096)
        }
        #expect(loads.withLock { $0 } == 0)
        let answer = try await session.respond(
            history: [], prompt: "full", effort: .xhigh, date: "2026-12-28", limit: 4096)
        #expect(answer == MuseAnswer(text: "answer", inputCount: count, outputCount: 1))
        #expect(processed.withLock { $0 } == count + 1)
        #expect(loads.withLock { $0 } == 1)
        await session.close()
    }

    @Test("Attention width decreases before a score tensor can reach the signed index limit")
    func boundaries() {
        let last = 1_048_575
        #expect(MuseContextWindow.prefillCount(at: 0, until: 8191) == 128)
        #expect(MuseContextWindow.prefillCount(at: 0, until: last) == 1024)
        #expect(MuseContextWindow.prefillCount(at: 2047, until: last) == 1)
        #expect(MuseContextWindow.prefillCount(at: 524_032, until: last) == 128)
        #expect(MuseContextWindow.prefillCount(at: 524_160, until: last) == 64)
        #expect(MuseContextWindow.prefillCount(at: last - 1, until: last) == 1)
    }

    @Test("Cancelling a long prefill releases that turn before resubmission")
    func cancel() async throws {
        let attempts = Mutex(0)
        let codec = MuseInferenceCodecFake { _, _, _, _ in Array(repeating: 1, count: 40_000) }
        let session = MuseSession(
            bundle: Self.bundle, contextWindow: .maximum, loadCodec: { _ in codec },
            loadModel: { _ in
                let attempt = attempts.withLock {
                    $0 += 1
                    return $0
                }
                return MuseInferenceModelFake(capacity: 40_960) { _, end, prefill in
                    if attempt == 1 && prefill && end >= 2048 { throw CancellationError() }
                }
            })
        await #expect(throws: CancellationError.self) {
            try await session.respond(history: [], prompt: "cancel", effort: .xhigh, date: "2026-12-28", limit: 2)
        }
        let retry = try await session.respond(
            history: [], prompt: "retry", effort: .xhigh, date: "2026-12-28", limit: 2)
        #expect(retry.text == "answer")
        #expect(attempts.withLock { $0 } == 2)
        await session.close()
    }
}
