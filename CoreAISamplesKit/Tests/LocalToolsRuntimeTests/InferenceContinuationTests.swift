import Foundation
import Synchronization
import Testing
import ToolContract

@testable import LocalToolsRuntime

struct InferenceContinuationTests {
    @Test("Only the requested supported model can advertise prefix continuation")
    func discover() async {
        let backend = InferenceBackend(
            capabilities: { .init(chatModel: "selected", embeddingModels: []) },
            load: { _ in
                Issue.record("A capability probe must not load a model")
                throw InferenceFailure.invalid
            })
        let service = LocalToolService(inference: backend) { _ in throw LocalToolFailure.unavailable }
        let key = "selected"
        let probe = InferenceOperation.prefixCapabilities(model: key)
        let info = await service.infer(InferenceRequest(id: UUID(), operation: probe)) { _ in }
        #expect(info.isValid(for: probe))
        #expect(!info.isValid(for: .extendedCapabilities(model: key)))
        let wrong = InferenceRequest(id: UUID(), operation: .prefixCapabilities(model: "other"))
        #expect(await service.infer(wrong) { _ in } == .failure(.versionMismatch))
    }

    @Test("Requests retain their own link and a failure or expiry closes the loaded session")
    func lifetime() async {
        let received = Mutex<[InferenceContinuation?]>([])
        let closes = Mutex(0)
        let backend = InferenceBackend(
            capabilities: { .init(chatModel: "selected", embeddingModels: []) },
            load: { _ in
                InferenceModel(
                    key: "selected",
                    run: { input, _ in
                        received.withLock { $0.append(input.continuation) }
                        if input.timeoutSeconds == 1 { throw InferenceFailure.cancelled }
                        return .answer(text: "ok", inputTokens: 82, generatedTokens: 13)
                    },
                    close: { closes.withLock { $0 += 1 } })
            })
        let service = LocalToolService(inference: backend) { _ in throw LocalToolFailure.unavailable }
        let first = InferenceContinuation(retain: UUID())
        let second = InferenceContinuation(retain: UUID(), previous: first.retain)
        let operation = InferenceOperation.extendedChat(
            model: "selected", prompt: "Q", history: [.init(user: "one", assistant: "A")])
        for link in [first, second] {
            let request = InferenceRequest(id: UUID(), operation: operation, continuation: link)
            let result = await service.infer(request) { _ in }
            #expect(result == .answer(text: "ok", inputTokens: 82, generatedTokens: 13))
        }
        #expect(closes.withLock { $0 } == 0)
        await service.expireIdle(at: .now + .seconds(91))
        #expect(closes.withLock { $0 } == 1)
        let failed = InferenceRequest(id: UUID(), operation: operation, timeoutSeconds: 1, continuation: first)
        #expect(await service.infer(failed) { _ in } == .failure(.cancelled))
        #expect(closes.withLock { $0 } == 2)
        let plain = InferenceRequest(id: UUID(), operation: operation)
        _ = await service.infer(plain) { _ in }
        let invalid = InferenceRequest(
            id: UUID(), operation: .chat(model: "selected", prompt: "Q"), continuation: first)
        #expect(await service.infer(invalid) { _ in } == .failure(.invalid))
        #expect(closes.withLock { $0 } == 3)
        #expect(received.withLock { $0 } == [first, second, first, nil])
    }
}
