import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseInferenceLifetimeTests {
    private static let fixture = URL(filePath: "/fixture/muse")

    private static func question(_ session: MuseSession) async throws -> MuseAnswer {
        try await session.respond(history: [], prompt: "input", effort: .low, date: "2026-12-22", limit: 4)
    }

    @Test("Cancellation during a non-cooperative graph call preempts errors and permits a new request")
    func cancelAndRetry() async throws {
        let blocked = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let loads = Mutex(0)
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in
                let first = loads.withLock {
                    $0 += 1
                    return $0 == 1
                }
                return MuseInferenceModelFake { _, _, _ in
                    if first {
                        await withCheckedContinuation { blocked.continuation.yield($0) }
                        throw MuseInferenceError.invalidModel
                    }
                }
            })
        var started = blocked.stream.makeAsyncIterator()
        let request = Task { try await Self.question(session) }
        let operation = try #require(await started.next())
        await #expect(throws: MuseInferenceError.busy) { try await Self.question(session) }
        request.cancel()
        operation.resume()
        blocked.continuation.finish()
        await #expect(throws: CancellationError.self) { try await request.value }
        let retry = try await Self.question(session)
        #expect(retry.text == "answer")
        #expect(loads.withLock { $0 } == 2)
        await session.close()
    }

    @Test("Concurrent close requests join the running call and discard its output")
    func closeWhileBusy() async throws {
        let blocked = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let waiting = AsyncStream<Void>.makeStream()
        let events = Mutex<[String]>([])
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in
                MuseInferenceModelFake { _, end, _ in
                    if end == 2 {
                        await withCheckedContinuation { blocked.continuation.yield($0) }
                        events.withLock { $0.append("returned") }
                    }
                }
            }, onCloseWaiting: { waiting.continuation.yield(()) })
        let request = Task { try await Self.question(session) }
        var started = blocked.stream.makeAsyncIterator()
        let operation = try #require(await started.next())
        var joined = waiting.stream.makeAsyncIterator()
        let first = Task {
            await session.close()
            events.withLock { $0.append("closed") }
        }
        let second = Task {
            await session.close()
            events.withLock { $0.append("closed") }
        }
        _ = await joined.next()
        _ = await joined.next()
        await #expect(throws: MuseInferenceError.closed) { try await Self.question(session) }
        operation.resume()
        blocked.continuation.finish()
        waiting.continuation.finish()
        await #expect(throws: CancellationError.self) { try await request.value }
        await first.value
        await second.value
        #expect(events.withLock { $0 } == ["returned", "closed", "closed"])
        await session.close()
        await #expect(throws: MuseInferenceError.closed) { try await Self.question(session) }
    }

    @Test("Closing during specialization prevents even the first call on the late model")
    func closeDuringLoad() async throws {
        let blocked = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let waiting = AsyncStream<Void>.makeStream()
        let session = MuseSession(
            bundle: Self.fixture, loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in
                await withCheckedContinuation { blocked.continuation.yield($0) }
                return MuseInferenceModelFake { _, _, _ in Issue.record("A closed session invoked the model") }
            }, onCloseWaiting: { waiting.continuation.yield(()) })
        let request = Task { try await Self.question(session) }
        var started = blocked.stream.makeAsyncIterator()
        let operation = try #require(await started.next())
        var joined = waiting.stream.makeAsyncIterator()
        let closer = Task { await session.close() }
        _ = await joined.next()
        operation.resume()
        blocked.continuation.finish()
        waiting.continuation.finish()
        await #expect(throws: CancellationError.self) { try await request.value }
        await closer.value
        await #expect(throws: MuseInferenceError.closed) { try await Self.question(session) }
    }
}
