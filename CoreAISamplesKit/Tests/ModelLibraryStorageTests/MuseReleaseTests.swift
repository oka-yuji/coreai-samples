import Foundation
import ModelLibraryFeature
import Testing

@testable import ModelLibraryStorage

struct MuseReleaseTests {
    private func select(in fixture: StoreFixture, damaged: Bool = false) throws -> String {
        var files = Array(try MuseModelArtifact.make().files.dropLast())
        let original = files[0]
        files[0] = ModelArtifactFile(path: original.path, bytes: original.bytes, sha256: sha256(Data("sample".utf8)))
        let manifest = Data(files.map { "\($0.sha256)  \($0.path)\n" }.joined().utf8)
        let digest = sha256(manifest)
        let pin = MuseRelease(
            repository: "fixture/sample", revision: distribution,
            manifestSHA256: damaged ? MuseModelArtifact.manifestSHA256 : digest, files: files)
        try fixture.write(["MuseRelease.json": try JSONEncoder().encode(pin)], to: fixture.root)
        return digest
    }

    @Test("A trusted local release selects a single revision and keeps the built-in catalog intact")
    func selection() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let initial = try MuseModelArtifact.selected(in: fixture.root)
        #expect(initial == (try MuseModelArtifact.make()))
        let digest = try select(in: fixture)
        let catalog = try MacDemoCatalog.make(library: fixture.root)
        let entry = try #require(catalog.model(MuseDemoCatalog.selection.modelID))
        let artifact = try #require(entry.artifacts.first)
        #expect(entry.artifacts.count == 1 && artifact.sourceRevision == digest)
        #expect(artifact.upstream?.revision == distribution && artifact.download == nil)
        let reference = try MacDemoCatalog.make()
        for id in ["qwen3.8-27b", "jev-27b", "embeddinggemma2"] {
            let model = try #require(catalog.model(id))
            #expect(model == reference.model(id))
            #expect(model.artifacts.allSatisfy { $0.download?.isValid == true })
        }
        let store = fixture.store()
        #expect(try await store.inspect(model: entry, artifact: artifact).isMissing)
        let prior = fixture.root.appending(path: "artifacts/\(initial.id)/\(MuseModelArtifact.manifestSHA256)")
        try fixture.write(["keep": Data([7])], to: prior)
        await #expect(throws: ManagedModelStoreError.contractMismatch("Muse release already installed")) {
            try await store.stagingDirectory(for: entry, artifact: artifact)
        }
        #expect(try Data(contentsOf: prior.appending(path: "keep")) == Data([7]))
    }

    @Test("An invalid pin fails closed for Muse without disabling the other models")
    func invalid() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        _ = try select(in: fixture, damaged: true)
        #expect(throws: ManagedModelStoreError.self) { try MuseModelArtifact.selected(in: fixture.root) }
        let catalog = try MacDemoCatalog.make(library: fixture.root)
        let entry = try #require(catalog.model(MuseDemoCatalog.selection.modelID))
        let artifact = try #require(entry.artifacts.first)
        await #expect(throws: ManagedModelStoreError.self) {
            try await fixture.store().stagingDirectory(for: entry, artifact: artifact)
        }
        let reference = try MacDemoCatalog.make()
        #expect(catalog == reference)
    }
}
