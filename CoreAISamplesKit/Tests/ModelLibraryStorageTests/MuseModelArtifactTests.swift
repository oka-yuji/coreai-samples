import Foundation
import ModelLibraryFeature
import Testing

@testable import ModelLibraryStorage

struct MuseModelArtifactTests {
    @Test("The Mac Muse demo accepts only a local copy of the pinned 44-file text release")
    func inventory() throws {
        let catalog = try MacDemoCatalog.make()
        let selection = MuseDemoCatalog.selection
        let model = try #require(catalog.model(selection.modelID))
        let artifact = try MuseModelArtifact.make()
        #expect(model.artifacts == [artifact] && model.defaultArtifactID == artifact.id)
        #expect(model.name == MuseDemoCatalog.title && model.platforms == [.macOS])
        #expect(catalog.allows(selection, platform: .macOS, audience: .release))
        #expect(!catalog.allows(selection, platform: .iOS, audience: .release))
        #expect(artifact.sourceKind == .localManifest && artifact.download == nil)
        #expect(ModelAcquisitionPolicy(artifact: artifact).preferredMethod == .importBundle)
        #expect(artifact.upstream?.repository == "meta-models/Muse-Glimmer-1.5-30B")
        #expect(artifact.upstream?.revision == "4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa")
        #expect(artifact.sourceRevision == "fd82f850aba22020c464cbeac86a3365aa2bf46bf3621328dd8f877de94e5626")
        #expect(artifact.localBundle?.manifestPath == "SHA256SUMS")
        #expect(artifact.files.count == 44 && Set(artifact.files.map(\.path)).count == 44)
        #expect(artifact.totalFileBytes == 29_629_633_270 && artifact.totalFileBytes == artifact.sizeBytes)
        let weights = try #require(artifact.files.first { $0.path == "evoLongFull.aimodel/main.mlirb" })
        #expect(weights.sha256 == "8e2afbfa90fbf50d0503e5a7a83849751658fb754db0d59f1a4ce3a0f815281d")
        #expect(throws: ManagedModelStoreError.contractMismatch("Muse SHA256SUMS")) {
            try MuseModelArtifact.validateManifest(Data("changed".utf8))
        }
    }

    @Test("A different model name or a truncated Muse inventory cannot reuse the trusted installation")
    func rejectsSubstitution() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        let artifact = try MuseModelArtifact.make()
        func model(_ id: String, _ item: ModelArtifact) -> LibraryModel {
            LibraryModel(
                id: id, name: MuseDemoCatalog.title, category: "Language Model", artifacts: [item],
                defaultArtifactID: item.id, platforms: [.macOS], demos: [])
        }
        let changed = ModelArtifact(
            id: artifact.id, title: artifact.title, contract: artifact.contract, platforms: artifact.platforms,
            upstream: artifact.upstream, files: Array(artifact.files.dropFirst()), localBundle: artifact.localBundle)
        let altered = model(MuseDemoCatalog.selection.modelID, changed)
        await #expect(throws: ManagedModelStoreError.contractMismatch("Muse inventory")) {
            try await store.stagingDirectory(for: altered, artifact: changed)
        }
        let alias = model("different-model", artifact)
        await #expect(throws: ManagedModelStoreError.invalidDefinition) {
            try await store.stagingDirectory(for: alias, artifact: artifact)
        }
    }

    @Test("A Muse lease prevents deletion and reimport and a rejected import preserves the chosen folder")
    func localSourceAndLease() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        let catalog = try MacDemoCatalog.make()
        let model = try #require(catalog.model(MuseDemoCatalog.selection.modelID))
        let artifact = try #require(model.artifacts.first)
        let identity = ModelArtifactIdentity(
            modelID: model.id, artifactID: artifact.id, contract: artifact.contract,
            revision: MuseModelArtifact.manifestSHA256, sourceKind: .localManifest)
        let marker = Data("keep".utf8)
        try fixture.write(["unexpected.txt": marker], to: fixture.documents)
        let lease = await store.lease(identity: identity, owner: UUID())
        await #expect(throws: ManagedModelStoreError.inUse) { try await store.delete(identity: identity) }
        await #expect(throws: ManagedModelStoreError.inUse) {
            try await store.copyForImport(from: fixture.documents, model: model, artifact: artifact) { _ in }
        }
        await lease.release()
        #expect(await store.activeLeases(identity: identity) == 0)
        await #expect(throws: ManagedModelStoreError.unexpectedFile("unexpected.txt")) {
            try await store.copyForImport(from: fixture.documents, model: model, artifact: artifact) { _ in }
        }
        #expect(try Data(contentsOf: fixture.documents.appending(path: "unexpected.txt")) == marker)
        #expect(try await store.inspect(model: model, artifact: artifact).isMissing)
    }
}
