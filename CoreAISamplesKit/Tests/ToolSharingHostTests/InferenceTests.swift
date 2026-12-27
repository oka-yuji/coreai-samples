import Foundation
import Synchronization
import Testing
import ToolContract

@testable import ToolSharingHost

@Suite(.timeLimit(.minutes(1)))
struct InferenceTests {
    @Test("A dispatch event on the default queue reaches the pressure monitor without main actor isolation")
    @MainActor
    func pressureNotification() async {
        let source = DispatchSource.makeUserDataAddSource()
        let signals = ToolServer.pressureSignals(from: source)
        source.activate()
        defer { source.cancel() }
        source.add(data: 1)
        var iterator = signals.makeAsyncIterator()
        let received = await iterator.next() != nil
        #expect(received)
    }

    @Test("A single connection receives current text with increasing numbers, then a final answer")
    func snapshots() async throws {
        let box = InferenceInbox()
        let connection = InferencePeer(inbox: box)
        let request = InferenceRequest(id: UUID(), operation: .chat(model: "sample", prompt: "A"))
        let replies = AsyncStream.makeStream(of: Data.self)
        defer { replies.continuation.finish() }
        let send: InferenceDelivery.Reply = { replies.continuation.yield($0) }
        connection.begin(try JSONEncoder().encode(request), withReply: send)
        var jobs = box.jobs.makeAsyncIterator()
        let job = try #require(await jobs.next())
        await box.process(
            job,
            perform: { _, emit in
                emit("X")
                emit("XY")
                emit("XYZ")
                return .answer(text: "XYZ", inputTokens: 2, generatedTokens: 5)
            }, release: {})
        var output = replies.stream.makeAsyncIterator()
        let first = try #require(await output.next())
        let one = try InferenceJSON.decode(InferenceEvent.self, from: first)
        #expect(one.sequence == 1 && one.result == .partial(text: "X"))
        connection.next(UUID(), after: 1, withReply: send)
        #expect(await output.next() == Data())
        connection.next(request.id, after: 1, withReply: send)
        let last = try #require(await output.next())
        let final = try InferenceJSON.decode(InferenceEvent.self, from: last)
        #expect(
            final.id == request.id && final.sequence == 4
                && final.result == .answer(text: "XYZ", inputTokens: 2, generatedTokens: 5))
        connection.cancel(request.id) { #expect(!$0) }
    }

    @Test(
        "Stop keeps the queue busy while noncooperative inference drains",
        arguments: [InferenceFailure.cancelled, .memoryPressure, .deadline])
    func drain(_ cause: InferenceFailure) async throws {
        let box = InferenceInbox()
        let connection = InferencePeer(inbox: box)
        let request = InferenceRequest(id: UUID(), operation: .chat(model: "sample", prompt: "A"))
        let data = try JSONEncoder().encode(request)
        let replies = AsyncStream.makeStream(of: Data.self)
        defer { replies.continuation.finish() }
        let send: InferenceDelivery.Reply = { replies.continuation.yield($0) }
        connection.begin(data, withReply: send)
        var jobs = box.jobs.makeAsyncIterator()
        let job = try #require(await jobs.next())
        let gate = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        defer { gate.continuation.finish() }
        let released = Mutex(false)
        async let work: Void = box.process(
            job,
            perform: { _, emit in
                emit("early")
                await withCheckedContinuation { gate.continuation.yield($0) }
                emit("stale")
                return .answer(text: "late", inputTokens: 1, generatedTokens: 1)
            }, release: { released.withLock { $0 = true } })
        var output = replies.stream.makeAsyncIterator()
        let first = try #require(await output.next())
        #expect(try InferenceJSON.decode(InferenceEvent.self, from: first).result == .partial(text: "early"))
        connection.next(request.id, after: 1, withReply: send)
        var waits = gate.stream.makeAsyncIterator()
        let resume = try #require(await waits.next())
        connection.cancel(UUID()) { #expect(!$0) }
        switch cause {
        case .cancelled: connection.cancel(request.id) { #expect($0) }
        case .memoryPressure: box.pressure()
        default: connection.interrupt(cause)
        }
        let second = InferencePeer(inbox: box)
        second.begin(data, withReply: send)
        let busy = try #require(await output.next())
        #expect(try InferenceJSON.decode(InferenceEvent.self, from: busy).result == .failure(.busy))
        #expect(!released.withLock { $0 })
        resume.resume()
        await work
        let end = try #require(await output.next())
        #expect(try InferenceJSON.decode(InferenceEvent.self, from: end).result == .failure(cause))
        #expect(released.withLock { $0 })
        let fresh = InferencePeer(inbox: box)
        let query = InferenceRequest(id: UUID(), operation: .capabilities)
        fresh.begin(try JSONEncoder().encode(query), withReply: send)
        let next = try #require(await jobs.next())
        let capabilities = InferenceCapabilities(chatModel: "sample", embeddingModels: [])
        await box.process(next, perform: { _, _ in .capabilities(capabilities) }, release: {})
        let response = try #require(await output.next())
        let event = try InferenceJSON.decode(InferenceEvent.self, from: response)
        #expect(event.id == query.id && event.result == .capabilities(capabilities))
    }

    @Test("A closed connection or a deadline before execution prevents work")
    func beforeStart() async throws {
        let box = InferenceInbox()
        for close in [false, true] {
            let peer = InferencePeer(inbox: box)
            let request = InferenceRequest(id: UUID(), operation: .capabilities)
            let results = Mutex<[Data]>([])
            peer.begin(try JSONEncoder().encode(request)) { data in results.withLock { $0.append(data) } }
            if close { peer.end() }
            var jobs = box.jobs.makeAsyncIterator()
            var job = try #require(await jobs.next())
            if !close { job.deadline = .now }
            await box.process(
                job,
                perform: { _, _ in
                    Issue.record("Unexpected start")
                    return .failure(.failed)
                }, release: {})
            let packets = results.withLock { $0 }
            if close {
                #expect(packets.isEmpty)
            } else {
                let data = try #require(packets.first)
                #expect(try InferenceJSON.decode(InferenceEvent.self, from: data).result == .failure(.deadline))
            }
        }
    }
}
