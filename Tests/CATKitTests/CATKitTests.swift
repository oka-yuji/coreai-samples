import Foundation
import Testing
import ToolSharingHost

@testable import CATKit
@testable import CATKitModels

@Suite(.timeLimit(.minutes(1)))
struct CATKitTests {
    @Test("SDK2 Responses must match the negotiated operation and version")
    func replies() {
        #expect(CATWire.decode(ToolMessage.success("hello"), for: .rewrite) == .text("hello"))
        #expect(CATWire.decode(ToolMessage.success("review"), for: .classify) == .category(.review))
        #expect(CATWire.decode(ToolMessage.success("write"), for: .classify) == .failure(.failed))
        #expect(CATWire.decode(ToolMessage.success("text"), for: .embed) == .failure(.failed))
        #expect(CATWire.decode(ToolMessage.embedding([1]), for: .embed) == .failure(.failed))
        let vector: [Float] = [1] + Array(repeating: 0, count: 767)
        #expect(CATWire.decode(ToolMessage.embedding(vector), for: .embed) == .vector(vector))
        #expect(
            CATWire.decode(Data(#"{"version":2,"status":"ok","value":"a"}"#.utf8), for: .rewrite) == .failure(.failed))
        #expect(CATWire.decode(ToolMessage.error("busy"), for: .rewrite) == .failure(.busy))
    }

    @Test("SDK3 Invalid embedded destinations fail before any XPC call")
    @MainActor
    func rejectsUnknownService() {
        var result: CATResult?
        let cancel = CATClient.start(.rewrite, text: "test", using: .embedded(service: "bad name")) { result = $0 }
        #expect(result == .failure(.disconnected))
        cancel()
    }

    @Test("SDK3 A missing service reports a single failure on the main actor")
    @MainActor
    func disconnect() async {
        let name = "com.coreai-samples.tests." + UUID().uuidString
        let connection = NSXPCConnection(machServiceName: name)
        let (stream, signal) = AsyncStream.makeStream(of: CATResult.self)
        let cancel = CATClient.send(.classify, text: "Test", connection: connection) { result in
            signal.yield(result)
            signal.finish()
        }
        defer { cancel() }
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == .failure(.disconnected))
    }

    @Test("SDK3 Cancelling discards the active reply and an invalid draft cannot open a connection")
    @MainActor
    func cancelRequest() async {
        var results: [CATResult] = []
        let unavailable = NSXPCConnection(machServiceName: "com.coreai-samples.tests." + UUID().uuidString)
        let stop = CATClient.send(.rewrite, text: "Test", connection: unavailable) { results.append($0) }
        stop()
        stop()
        let second = NSXPCConnection(machServiceName: "com.coreai-samples.tests." + UUID().uuidString)
        let finish = CATClient.send(.embed, text: "", connection: second) { results.append($0) }
        finish()
        #expect(results == [.failure(.invalid)])
        #expect(CATWire.encode(.rewrite, text: "a\u{202E}b") == nil)
        #expect(CATWire.encode(.classify, text: String(repeating: "a", count: 8193)) == nil)
    }

    @Test("SDK4 Missing and corrupt bundles cannot be used or remove their source")
    func badSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "input")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let original = source.appending(path: "data")
        try Data("original".utf8).write(to: original)
        let models = CATModelLibrary(directory: root.appending(path: "managed"))
        for model in CATModel.allCases {
            #expect(await models.status(model) == .missing)
            await #expect(throws: CATModelError.self) { try await models.install(model, from: source) }
            #expect(await models.status(model) == .missing)
            await #expect(throws: CATModelError.self) { try await models.remove(model) }
        }
        #expect(try Data(contentsOf: original) == Data("original".utf8))
    }
}
