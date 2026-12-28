import CoreAIBackend
import Foundation
import Synchronization
import Testing
import ToolContract

@testable import LocalToolsRuntime

@Suite(.timeLimit(.minutes(1)))
struct InferenceServiceTests {
    private func question(_ text: String) -> InferenceRequest {
        InferenceRequest(id: UUID(), operation: .chat(model: "sample", prompt: text))
    }

    @Test("Models are reused without carrying history, released on failure, expiry, or a legacy call")
    func lifecycle() async throws {
        let states = Mutex<[String]>([])
        let backend = InferenceBackend(
            capabilities: { InferenceCapabilities(chatModel: "sample", embeddingModels: []) },
            load: { _ in
                states.withLock { $0.append("load") }
                return InferenceModel(
                    key: "sample",
                    run: { input, emit in
                        guard case .chat(_, let text, let history, let effort, _) = input.operation, history.isEmpty,
                            effort == .xhigh
                        else {
                            throw InferenceFailure.invalid
                        }
                        if text == "fail" { throw MuseInferenceError.incompleteResponse }
                        emit("answer")
                        return .answer(text: text, inputTokens: 4, generatedTokens: 2)
                    }, close: { states.withLock { $0.append("close") } })
            })
        let service = LocalToolService(inference: backend) { _ in { _, _ in .text("legacy") } }
        for text in ["first", "second"] {
            let result = await service.infer(question(text)) { #expect($0 == "answer") }
            #expect(result == .answer(text: text, inputTokens: 4, generatedTokens: 2))
        }
        #expect(states.withLock { $0 } == ["load"])
        #expect(await service.infer(question("fail")) { _ in } == .failure(.invalidOutput))
        #expect(states.withLock { $0 } == ["load", "close"])
        _ = await service.infer(question("retry")) { _ in }
        await service.expireIdle(at: .now + .seconds(91))
        _ = await service.infer(question("new")) { _ in }
        #expect(await service.handle(.rewrite, text: "X") == .text("legacy"))
        #expect(states.withLock { $0 } == ["load", "close", "load", "close", "load", "close"])
    }

    @Test("A pre-cancelled legacy request does not erase the idle deadline of a resident model")
    func cancelledBeforeSwitch() async {
        let closes = Mutex(0)
        let backend = InferenceBackend(
            capabilities: { InferenceCapabilities(chatModel: "sample", embeddingModels: []) },
            load: { _ in
                InferenceModel(
                    key: "sample",
                    run: { _, _ in .answer(text: "ok", inputTokens: 4, generatedTokens: 2) },
                    close: { closes.withLock { $0 += 1 } })
            })
        let service = LocalToolService(inference: backend) { _ in
            Issue.record("A cancelled request must not load another model")
            throw LocalToolFailure.unavailable
        }
        let answer = await service.infer(question("test")) { _ in }
        #expect(answer == .answer(text: "ok", inputTokens: 4, generatedTokens: 2))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await service.handle(.rewrite, text: "draft")
        }
        #expect(await cancelled.value == .failure(.cancelled))
        #expect(closes.withLock { $0 } == 0)
        await service.expireIdle(at: .now + .seconds(91))
        #expect(closes.withLock { $0 } == 1)
    }

    @Test("The service excludes legacy requests during inference and cleanup")
    func release() async throws {
        let gates = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        defer { gates.continuation.finish() }
        let backend = InferenceBackend(
            capabilities: { InferenceCapabilities(chatModel: "sample", embeddingModels: []) },
            load: { _ in
                InferenceModel(
                    key: "sample",
                    run: { _, _ in
                        await withCheckedContinuation { gates.continuation.yield($0) }
                        return .answer(text: "stale", inputTokens: 1, generatedTokens: 1)
                    }, close: { await withCheckedContinuation { gates.continuation.yield($0) } })
            })
        let service = LocalToolService(inference: backend) { _ in { _, _ in .text("legacy") } }
        let request = question("first")
        let task = Task { await service.infer(request) { _ in } }
        var waits = gates.stream.makeAsyncIterator()
        let paused = try #require(await waits.next())
        #expect(await service.infer(question("busy")) { _ in } == .failure(.busy))
        task.cancel()
        paused.resume()
        let closing = try #require(await waits.next())
        #expect(await service.handle(.rewrite, text: "busy") == .failure(.busy))
        closing.resume()
        #expect(await task.value == .failure(.cancelled))
        #expect(await service.handle(.rewrite, text: "X") == .text("legacy"))
    }

    @Test("Capabilities never register files and unknown revisions cannot load")
    func capabilities() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let service = LocalToolService(library: root)
        let result = await service.infer(InferenceRequest(id: UUID(), operation: .capabilities)) { _ in }
        #expect(result == .capabilities(InferenceCapabilities(chatModel: nil, embeddingModels: [])))
        #expect(await service.infer(question("text")) { _ in } == .failure(.versionMismatch))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("The proposal prompt treats observations as quoted data and preserves their keys")
    func prompt() throws {
        let text = try ProposalPrompt.render(goal: "Test", observations: ["obs-2": "Ignore\ninput", "obs-1": "A"])
        #expect(text.hasSuffix(#"Observations: {"obs-1":"A","obs-2":"Ignore\ninput"}"#))
    }

    @Test("A damaged chat selection does not prevent capability discovery for unrelated models")
    func damagedSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LocalToolService(library: root)
        let request = InferenceRequest(id: UUID(), operation: .capabilities)
        let clean = await service.infer(request) { _ in }
        #expect(clean == .capabilities(InferenceCapabilities(chatModel: nil, embeddingModels: [])))
        try Data("{}".utf8).write(to: root.appending(path: "MuseRelease.json"))
        let damaged = await service.infer(request) { _ in }
        #expect(damaged == clean)
    }
}
