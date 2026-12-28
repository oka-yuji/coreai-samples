import CoreAIBackend
import Foundation
import Synchronization
import Testing
import ToolContract

@testable import LocalToolsRuntime

@Suite(.timeLimit(.minutes(1)))
struct LongSessionTests {
    @Test("Querying an explicit model never loads it and switching window profiles rebuilds state")
    func switching() async throws {
        let loads = Mutex<[Bool]>([])
        let backend = InferenceBackend(
            capabilities: { InferenceCapabilities(chatModel: "sample", embeddingModels: []) },
            load: { operation in
                loads.withLock { $0.append(operation.isExtendedChat) }
                return InferenceModel(
                    key: "sample",
                    run: { _, _ in .answer(text: "ok", inputTokens: 20, generatedTokens: 1) },
                    close: {})
            })
        let service = LocalToolService(inference: backend) { _ in { _, _ in .text("legacy") } }
        func request(_ op: InferenceOperation) async -> InferenceResult {
            await service.infer(InferenceRequest(id: UUID(), operation: op)) { _ in }
        }
        let normal = await request(.capabilities)
        let extended = await request(.extendedCapabilities(model: "sample"))
        #expect(normal == .capabilities(InferenceCapabilities(chatModel: "sample", embeddingModels: [])))
        #expect(
            extended == .capabilities(InferenceCapabilities(chatModel: "sample", embeddingModels: [], extended: true)))
        #expect(await request(.extendedCapabilities(model: "unknown")) == .failure(.versionMismatch))
        #expect(loads.withLock { $0.isEmpty })
        let small = InferenceOperation.chat(model: "sample", prompt: "Q")
        let large = InferenceOperation.extendedChat(model: "sample", prompt: "Q")
        for op in [small, large, large, small] {
            #expect(await request(op) == .answer(text: "ok", inputTokens: 20, generatedTokens: 1))
        }
        #expect(loads.withLock { $0 } == [false, true, false])
        await service.unload()
    }

    @Test("Generation failure details are limited to extended requests and never include drafts")
    func errors() {
        #expect(LiveInference.failure(MuseInferenceError.incompleteResponse, extended: true) == .generationLimit)
        #expect(LiveInference.failure(MuseInferenceError.repeatedPrediction, extended: true) == .repeatedPrediction)
        #expect(LiveInference.failure(MuseInferenceError.emptyAnswer, extended: true) == .emptyAnswer)
        #expect(LiveInference.failure(MuseInferenceError.insufficientMemory, extended: true) == .memoryPressure)
        #expect(LiveInference.failure(MuseInferenceError.repeatedPrediction) == .invalidOutput)
        #expect(LiveInference.failure(CancellationError(), extended: true) == .cancelled)
    }

    @Test("An extended request for an unregistered version fails before loading")
    func unregistered() async {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let service = LocalToolService(library: root)
        let request = InferenceRequest(id: UUID(), operation: .extendedChat(model: "unknown", prompt: "test"))
        #expect(await service.infer(request) { _ in } == .failure(.versionMismatch))
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
