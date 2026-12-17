import Foundation
import ModelLibraryFeature
import Testing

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
}
