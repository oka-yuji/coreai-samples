import Foundation
import Testing
import ToolContract

@testable import ToolSharingHost

@Suite(.timeLimit(.minutes(1)))
struct LongChatTests {
    @Test("Only extended chat accepts longer deadlines and larger requests")
    func limits() throws {
        let text = String(repeating: "x", count: 524_289)
        let normal = InferenceRequest(id: UUID(), operation: .chat(model: "test", prompt: text))
        #expect(throws: InferenceFailure.limitExceeded) { try normal.validate() }
        let oldData = try JSONEncoder().encode(normal)
        #expect(throws: InferenceFailure.invalid) { try InferenceJSON.decode(InferenceRequest.self, from: oldData) }
        let long = InferenceRequest(
            id: UUID(), operation: .extendedChat(model: "test", prompt: text), timeoutSeconds: 10_800)
        try long.validate()
        let data = try JSONEncoder().encode(long)
        #expect(try InferenceJSON.decode(InferenceRequest.self, from: data) == long)
        for op in [
            InferenceOperation.capabilities, .chat(model: "test", prompt: "q"),
            .propose(model: "test", goal: "g", observations: ["a": "1"]),
            .embed(model: "test", purpose: .query, text: "q"),
        ] {
            #expect(throws: InferenceFailure.limitExceeded) {
                try InferenceRequest(id: UUID(), operation: op, timeoutSeconds: 1801).validate()
            }
        }
        #expect(throws: InferenceFailure.limitExceeded) {
            try InferenceRequest(id: UUID(), operation: long.operation, timeoutSeconds: 10_801).validate()
        }
    }

    @Test("Model, history, payload, reservation and token limits are checked independently")
    func boundaries() throws {
        let pair = InferenceTurn(user: "q", assistant: "a")
        let history = Array(repeating: pair, count: 39)
        let prompt = String(repeating: "x", count: 8 * 1024 * 1024 - 78)
        let op = InferenceOperation.extendedChat(model: "test", prompt: prompt, history: history)
        try InferenceRequest(id: UUID(), operation: op).validate()
        let invalid: [InferenceOperation] = [
            .extendedChat(model: "test", prompt: prompt + "x", history: history),
            .extendedChat(model: "test", prompt: "q", history: history + [pair]),
            .extendedChat(model: "test", prompt: "q", limit: 4097),
        ]
        for value in invalid {
            #expect(throws: InferenceFailure.limitExceeded) {
                try InferenceRequest(id: UUID(), operation: value).validate()
            }
        }
        let max = InferenceResult.answer(text: "ok", inputTokens: 1_044_480, generatedTokens: 1)
        #expect(max.isValid(for: op))
        #expect(!max.isValid(for: .chat(model: "test", prompt: "q")))
        #expect(!InferenceResult.answer(text: "ok", inputTokens: 1_044_481, generatedTokens: 1).isValid(for: op))
        let info = InferenceCapabilities(chatModel: "test", embeddingModels: [], extended: true)
        #expect(InferenceResult.capabilities(info).isValid(for: .extendedCapabilities(model: "test")))
        #expect(!InferenceResult.capabilities(info).isValid(for: .extendedCapabilities(model: "other")))
        #expect(!InferenceResult.capabilities(info).isValid(for: .capabilities))
    }

    @Test("Read events are never replies and only extended requests receive progress")
    func progress() async throws {
        let op = InferenceOperation.extendedChat(model: "test", prompt: "q")
        let progress = InferenceResult.progress(phase: .reading, processed: 128, total: 1024)
        #expect(progress.isValid(for: op))
        #expect(!progress.isFinal)
        #expect(!progress.isValid(for: .chat(model: "test", prompt: "q")))
        #expect(!InferenceResult.progress(phase: .reading, processed: 3, total: 2).isValid(for: op))
        #expect(!InferenceResult.progress(phase: .generating, processed: 1, total: 2).isValid(for: op))
        let inbox = InferenceInbox()
        let peer = InferencePeer(inbox: inbox)
        let replies = AsyncStream.makeStream(of: Data.self)
        defer { replies.continuation.finish() }
        let reply: InferenceDelivery.Reply = { replies.continuation.yield($0) }
        let request = InferenceRequest(id: UUID(), operation: op)
        peer.begin(try JSONEncoder().encode(request), withReply: reply)
        var jobs = inbox.jobs.makeAsyncIterator()
        let job = try #require(await jobs.next())
        await inbox.process(
            job,
            perform: { _, updates in
                updates.report(.reading, processed: 128, total: 1024)
                updates("a")
                return .answer(text: "answer", inputTokens: 1024, generatedTokens: 2)
            }, release: {})
        var received = replies.stream.makeAsyncIterator()
        let first = try #require(await received.next())
        #expect(try InferenceJSON.decode(InferenceEvent.self, from: first).result == progress)
        peer.next(request.id, after: 1, withReply: reply)
        let last = try #require(await received.next())
        let final = try InferenceJSON.decode(InferenceEvent.self, from: last)
        #expect(final.sequence == 3 && final.result.isFinal)
        #expect(final.result == .answer(text: "answer", inputTokens: 1024, generatedTokens: 2))
    }
}
