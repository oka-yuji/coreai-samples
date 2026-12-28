import CoreAIBackend
import EmbeddingCore
import EmbeddingRuntime
import Foundation
import ModelLibraryFeature
import ModelLibraryStorage
import ToolContract

struct LiveInference: Sendable {
    let root: URL

    var backend: InferenceBackend {
        InferenceBackend(capabilities: { try await capabilities() }, load: { try await load($0) })
    }

    private func capabilities() async throws -> InferenceCapabilities {
        let catalog = try MacDemoCatalog.make(library: root)
        let store = ManagedModelStore(root: root)
        func installed(_ id: String) async throws -> [String] {
            guard let model = catalog.model(id) else { return [] }
            var keys: [String] = []
            for item in model.artifacts {
                try Task.checkCancellation()
                do {
                    if try await store.isRegisteredForInference(model: model, artifact: item) {
                        keys.append(Self.key(item))
                    }
                } catch {
                    try Task.checkCancellation()
                    continue
                }
            }
            return keys
        }
        let chat = try await installed(MuseDemoCatalog.selection.modelID)
        let embedding = try await installed(LocalTool.embed.modelID)
        return InferenceCapabilities(chatModel: chat.first, embeddingModels: embedding)
    }

    private static func key(_ artifact: ModelArtifact) -> String {
        artifact.id + "@" + (artifact.sourceRevision ?? "")
    }

    private func load(_ operation: InferenceOperation) async throws -> InferenceModel {
        let id: String
        let key: String
        switch operation {
        case .capabilities, .extendedCapabilities, .prefixCapabilities: throw InferenceFailure.invalid
        case .chat(let value, _, _, _, _), .extendedChat(let value, _, _, _, _),
            .propose(let value, _, _, _, _):
            id = MuseDemoCatalog.selection.modelID
            key = value
        case .embed(let value, _, _):
            id = LocalTool.embed.modelID
            key = value
        }
        let catalog = try MacDemoCatalog.make(library: root)
        guard let model = catalog.model(id), let artifact = model.artifacts.first(where: { Self.key($0) == key })
        else { throw InferenceFailure.versionMismatch }
        let use = try await ManagedModelStore(root: root).openForService(model: model, artifact: artifact)
        try Task.checkCancellation()
        if id == LocalTool.embed.modelID {
            let embedding = EmbeddingModel()
            try await embedding.load(directory: use.directory)
            return InferenceModel(
                key: key,
                run: { input, _ in
                    guard case .embed(let requested, let purpose, let text) = input.operation, requested == key else {
                        throw InferenceFailure.versionMismatch
                    }
                    let role: EmbeddingTextRole = purpose == .query ? .query : .document
                    let vector = try await embedding.encode(text, role: role)
                    return .embedding(model: key, purpose: purpose, vector: vector.values)
                },
                close: {
                    try? await embedding.unload()
                    use.close()
                })
        }
        let session = MuseSession(
            bundle: use.directory, contextWindow: operation.isExtendedChat ? .maximum : .standard)
        return InferenceModel(
            key: key,
            run: { input, progress in
                try await Self.generate(input, session: session, progress: progress)
            },
            close: {
                await session.close()
                use.close()
            })
    }

    private static func generate(
        _ request: InferenceRequest, session: MuseSession, progress: InferenceUpdates
    ) async throws -> InferenceResult {
        let operation = request.operation
        let date = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        switch operation {
        case .chat(_, let prompt, let history, let effort, let limit),
            .extendedChat(_, let prompt, let history, let effort, let limit):
            guard let level = MuseEffort(rawValue: effort.rawValue) else { throw InferenceFailure.unsupported }
            let reply = try await session.respond(
                history: history.map { MuseTurn(user: $0.user, assistant: $0.assistant) },
                prompt: prompt, effort: level, date: date, limit: limit,
                continuation: request.continuation.map { MuseContinuation(retain: $0.retain, previous: $0.previous) },
                inputProgress: { event in
                    guard operation.isExtendedChat else { return }
                    switch event {
                    case .preparing: progress.report(.preparing)
                    case .reading(let done, let total): progress.report(.reading, processed: done, total: total)
                    case .generating: progress.report(.generating)
                    }
                },
                progress: { progress($0) })
            return .answer(text: reply.text, inputTokens: reply.inputCount, generatedTokens: reply.outputCount)
        case .propose(_, let goal, let sources, let effort, let limit):
            guard let level = MuseEffort(rawValue: effort.rawValue) else { throw InferenceFailure.unsupported }
            let prompt = try ProposalPrompt.render(goal: goal, observations: sources)
            let reply = try await session.respond(history: [], prompt: prompt, effort: level, date: date, limit: limit)
            return .proposal(try InferenceProposal.parse(reply.text, sources: sources))
        default: throw InferenceFailure.invalid
        }
    }

    static func failure(_ error: any Error, extended: Bool = false) -> InferenceFailure {
        if Task.isCancelled || error is CancellationError { return .cancelled }
        switch error {
        case let failure as InferenceFailure: return failure
        case ManagedModelStoreError.notInstalled: return .notInstalled
        case ManagedModelStoreError.inUse, MuseInferenceError.busy: return .busy
        case is ManagedModelStoreError, MuseInferenceError.invalidModel: return .versionMismatch
        case MuseInferenceError.invalidRequest: return .invalid
        case MuseInferenceError.invalidLimit, MuseInferenceError.contextExceeded, EmbeddingError.tooManyTokens:
            return .limitExceeded
        case MuseInferenceError.insufficientMemory: return .memoryPressure
        case MuseInferenceError.repeatedPrediction: return extended ? .repeatedPrediction : .invalidOutput
        case MuseInferenceError.emptyAnswer: return extended ? .emptyAnswer : .invalidOutput
        case MuseInferenceError.incompleteResponse: return extended ? .generationLimit : .invalidOutput
        case MuseInferenceError.invalidPrediction: return .invalidOutput
        default: return .failed
        }
    }
}
