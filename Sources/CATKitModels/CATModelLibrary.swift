import Foundation
import ModelLibraryFeature
import ModelLibraryStorage

public actor CATModelLibrary {
    private let store: ManagedModelStore
    private var changing = false

    public init(directory: URL) {
        store = ManagedModelStore(root: directory, removeMigratedSources: false)
    }

    public func status(_ model: CATModel) async -> CATModelState {
        do {
            let (item, artifact) = try definition(model)
            switch try await store.inspect(model: item, artifact: artifact) {
            case .ready: return .ready
            case .missing: return .missing
            case .invalid: return .invalid
            }
        } catch { return .invalid }
    }

    public func install(_ model: CATModel, from source: URL) async throws {
        guard !changing else { throw CATModelError.inUse }
        changing = true
        defer { changing = false }
        guard source.isFileURL, !source.path.isEmpty else { throw CATModelError.invalid }
        let (item, artifact) = try definition(model)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard !Task.isCancelled else { throw CATModelError.cancelled }
        if await status(model) == .ready { throw CATModelError.installed }
        let report = await store.migrate(candidates: [source], model: item, artifact: artifact)
        switch report.outcomes[source] {
        case .migrated: break
        case .skipped: throw CATModelError.installed
        case .undetermined(let failure), .failed(let failure): throw map(failure)
        case nil: throw CATModelError.invalid
        }
    }

    public func importFromTools(_ model: CATModel) async throws {
        let (_, artifact) = try definition(model)
        guard let revision = artifact.sourceRevision else { throw CATModelError.invalid }
        let source = URL.applicationSupportDirectory.appending(path: "com.coreai-samples.DemoApp")
            .appending(path: "ModelLibrary/artifacts").appending(path: artifact.id).appending(path: revision)
        try await install(model, from: source)
    }

    public func remove(_ model: CATModel) async throws {
        guard !changing else { throw CATModelError.inUse }
        changing = true
        defer { changing = false }
        let (_, artifact) = try definition(model)
        guard let revision = artifact.sourceRevision else { throw CATModelError.invalid }
        let identity = ModelArtifactIdentity(
            modelID: model.rawValue, artifactID: artifact.id, contract: artifact.contract, revision: revision)
        guard !Task.isCancelled else { throw CATModelError.cancelled }
        do { _ = try await store.delete(identity: identity) } catch { throw map(error) }
    }

    private func definition(_ model: CATModel) throws -> (LibraryModel, ModelArtifact) {
        guard let item = try MacDemoCatalog.make().model(model.rawValue),
            let artifact = item.artifacts.first(where: { $0.id == item.defaultArtifactID })
        else { throw CATModelError.invalid }
        return (item, artifact)
    }

    private func map(_ error: any Error) -> CATModelError {
        if error is CancellationError { return .cancelled }
        switch error as? ManagedModelStoreError {
        case .inUse: return .inUse
        case .insufficientSpace: return .insufficientSpace
        case .notInstalled: return .unavailable
        default: return .invalid
        }
    }
}
