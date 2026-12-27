import ConversationFeature
import CoreAIBackend
import FeatureStore
import Foundation
import ModelLibraryFeature
import ModelLibraryStorage

@MainActor
final class MuseChatRunner {
    private var active = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var model: MuseSession?
    private var directory: ModelDirectoryUse?
    private var relinquish: (@MainActor () async -> Void)?
    private let currentDate: () -> String

    init(
        currentDate: @escaping () -> String = {
            Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        }
    ) {
        self.currentDate = currentDate
    }

    func run(_ effect: MuseChatEffect, send: (MuseChatAction) -> Void) async {
        switch effect {
        case .close:
            if active { await withCheckedContinuation { waiting.append($0) } }
            await release()
            send(.stopped)
        case .respond(let directory, let exchanges, let prompt, let effort):
            active = true
            defer {
                active = false
                let pending = waiting
                waiting.removeAll()
                for waiter in pending { waiter.resume() }
            }
            do {
                guard let level = MuseEffort(rawValue: effort) else { throw MuseInferenceError.invalidRequest }
                let session = try await open(directory)
                try Task.checkCancellation()
                let history = exchanges.map { MuseTurn(user: $0.question, assistant: $0.answer) }
                let answer = try await session.respond(
                    history: history, prompt: prompt, effort: level, date: currentDate(), limit: 4096)
                try Task.checkCancellation()
                send(.received(answer.text, outputCount: answer.outputCount))
            } catch {
                await release()
                if !Task.isCancelled { send(.failed(Self.failure(error))) }
            }
        }
    }

    private func open(_ url: URL) async throws -> MuseSession {
        if let model, directory?.directory.standardizedFileURL.path == url.standardizedFileURL.path { return model }
        await release()
        let modelID = MuseDemoCatalog.selection.modelID
        guard let entry = try MacDemoCatalog.make(library: MacModelLibraryServices.root).model(modelID),
            let artifact = entry.artifacts.first,
            artifact.id == MuseModelArtifact.id
        else { throw ManagedModelStoreError.invalidDefinition }
        try Task.checkCancellation()
        relinquish = try await MacModelLibraryServices.acquire(url.path, modelID: modelID)
        try Task.checkCancellation()
        let fileUse = try await MacModelLibraryServices.storage.openForInference(model: entry, artifact: artifact)
        directory = fileUse
        try Task.checkCancellation()
        let session = MuseSession(bundle: fileUse.directory)
        model = session
        return session
    }

    private func release() async {
        await model?.close()
        model = nil
        directory?.close()
        directory = nil
        let releaseUsage = relinquish
        relinquish = nil
        await releaseUsage?()
    }

    private static func failure(_ error: any Error) -> MuseChatFailure {
        if error is ManagedModelStoreError { return .unavailable }
        switch error as? MuseInferenceError {
        case .contextExceeded: return .contextLimit
        case .invalidRequest: return .invalidInput
        case .incompleteResponse, .repeatedPrediction: return .unfinished
        case .invalidModel: return .unavailable
        default: return .inference
        }
    }
}
