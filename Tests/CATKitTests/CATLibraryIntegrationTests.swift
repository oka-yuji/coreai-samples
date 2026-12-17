import CATKitModels
import Foundation
import Testing

struct CATLibraryIntegrationTests {
    @Test(
        "SDK4 In-use resources reject deletion and removing a managed model preserves its source",
        .enabled(if: ProcessInfo.processInfo.environment["CATKIT_EMBEDDING_SOURCE"] != nil),
        .timeLimit(.minutes(10)))
    func modelLifetime() async throws {
        let source = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["CATKIT_EMBEDDING_SOURCE"]))
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let library = CATModelLibrary(directory: root)
        try await library.install(.embedding, from: source)
        #expect(await library.status(.embedding) == .ready)
        await #expect(throws: CATModelError.installed) { try await library.install(.embedding, from: source) }
        let folder = root.appending(path: "artifacts/embeddinggemma2-fp16-safe-s128-v70")
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_SH | LOCK_NB) == 0)
        await #expect(throws: CATModelError.inUse) { try await library.remove(.embedding) }
        #expect(await library.status(.embedding) == .ready)
        try #require(flock(descriptor, LOCK_UN) == 0)
        try await library.remove(.embedding)
        #expect(await library.status(.embedding) == .missing)
        #expect(manager.fileExists(atPath: source.appending(path: "text.aimodel").path))
    }
}
