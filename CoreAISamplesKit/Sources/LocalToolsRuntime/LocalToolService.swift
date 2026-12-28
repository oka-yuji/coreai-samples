import Foundation
import ToolContract

public actor LocalToolService {
    typealias Run = @Sendable (LocalTool, String) async throws -> LocalToolResult
    typealias Load = @Sendable (LocalTool) async throws -> Run

    private let load: Load
    private let inference: InferenceBackend?
    private var model: InferenceModel?
    private var extendedModel = false
    private var loaded: (tool: LocalTool, run: Run)?
    private var busy = false
    private var expiry: ContinuousClock.Instant?
    var resident: LocalTool? { loaded?.tool }

    init(inference: InferenceBackend? = nil, load: @escaping Load) {
        self.inference = inference
        self.load = load
    }

    public init(library: URL) {
        inference = LiveInference(root: library).backend
        self.load = { try await LiveTools.load($0, library: library) }
    }

    public func handle(_ tool: LocalTool, text: String) async -> LocalToolResult {
        guard !busy else { return .failure(.busy) }
        guard Self.valid(text) else { return .failure(.invalid) }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        busy = true
        defer { busy = false }
        expiry = nil
        do {
            await releaseModel()
            try Task.checkCancellation()
            if loaded?.tool.modelID != tool.modelID {
                loaded = nil
                loaded = (tool, try await load(tool))
            }
            try Task.checkCancellation()
            guard let run = loaded?.run else { throw LocalToolFailure.unavailable }
            let result = try await run(tool, text)
            try Task.checkCancellation()
            loaded?.tool = tool
            expiry = .now + .seconds(90)
            return result
        } catch {
            loaded = nil
            if Task.isCancelled || error is CancellationError { return .failure(.cancelled) }
            return .failure(error as? LocalToolFailure ?? .failed)
        }
    }

    public func infer(_ request: InferenceRequest, progress: @escaping @Sendable (String) -> Void) async
        -> InferenceResult
    {
        await infer(
            request,
            updates: InferenceUpdates { value in
                if case .partial(let text) = value { progress(text) }
            })
    }

    public func infer(_ request: InferenceRequest, updates: InferenceUpdates) async -> InferenceResult {
        guard let inference else { return .failure(.unsupported) }
        guard !busy else { return .failure(.busy) }
        busy = true
        defer { busy = false }
        do {
            try request.validate()
            try Task.checkCancellation()
            let key: String
            switch request.operation {
            case .capabilities: return .capabilities(try await inference.capabilities())
            case .extendedCapabilities(let expected), .prefixCapabilities(let expected):
                let caps = try await inference.capabilities()
                guard caps.chatModel == expected else { return .failure(.versionMismatch) }
                let prefix: Bool
                if case .prefixCapabilities = request.operation { prefix = true } else { prefix = false }
                return .capabilities(
                    InferenceCapabilities(
                        chatModel: expected, embeddingModels: caps.embeddingModels,
                        extended: true, prefix: prefix))
            case .chat(let id, _, _, _, _), .extendedChat(let id, _, _, _, _),
                .propose(let id, _, _, _, _), .embed(let id, _, _):
                key = id
            }
            let expired = expiry.map { $0 <= .now } ?? false
            expiry = nil
            loaded = nil
            if expired || model?.key != key || extendedModel != request.operation.isExtendedChat {
                await releaseModel()
                try Task.checkCancellation()
                model = try await inference.load(request.operation)
                extendedModel = request.operation.isExtendedChat
            }
            try Task.checkCancellation()
            guard let model, model.key == key else { throw InferenceFailure.versionMismatch }
            let value = try await model.run(request, updates)
            try Task.checkCancellation()
            guard value.isFinal, value.isValid(for: request.operation) else { throw InferenceFailure.invalidOutput }
            if case .failure(let error) = value { throw error }
            expiry = .now + .seconds(90)
            return value
        } catch {
            await releaseModel()
            return .failure(LiveInference.failure(error, extended: request.operation.isExtendedChat))
        }
    }

    public func expireIdle(at now: ContinuousClock.Instant = .now) async {
        if let expiry, now >= expiry { await unload() }
    }

    public func unload() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        expiry = nil
        loaded = nil
        await releaseModel()
    }

    private func releaseModel() async {
        let previous = model
        model = nil
        await previous?.close()
    }

    static func valid(_ text: String) -> Bool { ToolText.isValid(text) }
}
