import CoreAIBackend
import EmbeddingCore
import Foundation
import ModelLibraryFeature
import Testing

@testable import LocalToolsRuntime
@testable import ModelLibraryStorage

struct ExternalUseTests {
    @Test("RT1 An altered artifact is rejected even with a valid registration")
    func corrupted() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let sample = try Sample.gliner()
        let owner = fixture.store()
        let resource = try await fixture.install(sample, into: owner)
        let path = try #require(sample.files.keys.first)
        try Data().write(to: resource.directory.appending(path: path))
        await #expect(throws: ManagedModelStoreError.self) {
            try await fixture.store().openForInference(model: sample.model, artifact: sample.artifact)
        }
        _ = try await owner.delete(identity: resource.identity)
    }

    @Test("RT1 Length errors keep the resident resource available for a shorter request")
    func modelLimits() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let sample = try Sample.gliner()
        let owner = fixture.store()
        let resource = try await fixture.install(sample, into: owner)
        let service = LocalToolService { _ in
            let use = try await owner.openForInference(model: sample.model, artifact: sample.artifact)
            return LiveTools.holding(use) { _, text in
                switch text {
                case "input": throw EmbeddingError.tooManyTokens(129)
                case "choice": throw TypedDecisionError.tooManyTokens(count: 129, limit: 128)
                case "output": return try LiveTools.completedDraft("partial", reason: "maxTokens")
                default: return .text(text)
                }
            }
        }
        for text in ["input", "choice", "output"] {
            #expect(await service.handle(.rewrite, text: text) == .failure(.invalid))
            #expect(await service.resident == .rewrite)
            await #expect(throws: ManagedModelStoreError.inUse) { try await owner.delete(identity: resource.identity) }
            #expect(await service.handle(.rewrite, text: "retry") == .text("retry"))
        }
        await service.unload()
        #expect(try await owner.delete(identity: resource.identity) > 0)
    }

    @Test("RT2 Live inference keeps its folder locked until a switch or expiry")
    func switchAndExpiry() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let first = try Sample.gliner()
        let second = try Sample.embedding()
        let owner = fixture.store()
        let original = try await fixture.install(first, into: owner)
        let next = try await fixture.install(second, into: owner)
        let reader = fixture.store()
        let service = LocalToolService { tool in
            let sample = tool == .rewrite ? first : second
            let use = try await reader.openForInference(model: sample.model, artifact: sample.artifact)
            return LiveTools.holding(use) { _, text in .text(text) }
        }
        #expect(await service.handle(.rewrite, text: "one") == .text("one"))
        await #expect(throws: ManagedModelStoreError.inUse) { try await owner.delete(identity: original.identity) }
        #expect(await service.handle(.embed, text: "two") == .text("two"))
        #expect(try await owner.delete(identity: original.identity) > 0)
        await #expect(throws: ManagedModelStoreError.inUse) { try await owner.delete(identity: next.identity) }
        await service.expireIdle(at: .now + .seconds(91))
        #expect(try await owner.delete(identity: next.identity) > 0)
    }

    @Test("RT2 A second store cannot remove or replace a resource held by a service")
    func externalUse() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let sample = try Sample.gliner()
        let owner = fixture.store()
        let resource = try await fixture.install(sample, into: owner)
        let reader = fixture.store()
        let use = try await reader.openForInference(model: sample.model, artifact: sample.artifact)
        #expect(use.directory == resource.directory)
        await #expect(throws: ManagedModelStoreError.inUse) {
            try await owner.delete(identity: resource.identity)
        }
        await #expect(throws: ManagedModelStoreError.inUse) {
            try await fixture.install(sample, into: owner)
        }
        use.close()
        #expect(try await owner.delete(identity: resource.identity) > 0)
    }

    @Test("Chat readers can coexist while the inference service and mutations require exclusive access")
    func chatReaders() throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let directory = fixture.root.appending(path: "model")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = try ModelDirectoryUse(directory: directory, artifactID: MuseModelArtifact.id, service: false)
        let second = try ModelDirectoryUse(directory: directory, artifactID: MuseModelArtifact.id, service: false)
        first.close()
        #expect(throws: ManagedModelStoreError.inUse) {
            try ModelDirectoryUse(directory: directory, artifactID: MuseModelArtifact.id, service: true)
        }
        #expect(throws: ManagedModelStoreError.inUse) { try ModelDirectoryUse(directory: directory, exclusive: true) }
        second.close()
        let service = try ModelDirectoryUse(directory: directory, artifactID: MuseModelArtifact.id, service: true)
        defer { service.close() }
        #expect(throws: ManagedModelStoreError.inUse) {
            try ModelDirectoryUse(directory: directory, artifactID: MuseModelArtifact.id, service: false)
        }
    }
}
