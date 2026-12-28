import CATKit
import Foundation
import Testing
import ToolContract

struct ContinuationRequestTests {
    @Test("Only extended chat can pass a distinct one-use continuation")
    func wire() throws {
        let id = UUID()
        let link = InferenceContinuation(retain: UUID(), previous: UUID())
        let first = InferenceOperation.extendedChat(model: "a", prompt: "one")
        let pair = InferenceTurn(user: "one", assistant: "A")
        let second = InferenceOperation.extendedChat(model: "a", prompt: "two", history: [pair])
        let plain = try JSONEncoder().encode(InferenceRequest(id: id, operation: first))
        #expect(!String(decoding: plain, as: UTF8.self).contains("continuation"))
        let request = InferenceRequest(id: id, operation: second, continuation: link)
        try request.validate()
        let encoded = try JSONEncoder().encode(request)
        #expect(try InferenceJSON.decode(InferenceRequest.self, from: encoded) == request)
        let same = InferenceContinuation(retain: id, previous: id)
        for invalid in [
            InferenceRequest(id: id, operation: .chat(model: "a", prompt: "Q"), continuation: link),
            InferenceRequest(id: id, operation: first, continuation: link),
            InferenceRequest(id: id, operation: .prefixCapabilities(model: "a"), continuation: link),
            InferenceRequest(id: id, operation: second, continuation: same),
            InferenceRequest(id: id, operation: second, continuation: InferenceContinuation(retain: id)),
        ] {
            #expect(throws: InferenceFailure.invalid) { try invalid.validate() }
        }
    }

    @Test("A prefix probe is distinct from either existing capability response")
    func probe() throws {
        let op = InferenceOperation.prefixCapabilities(model: "sample")
        let normal = InferenceCapabilities(chatModel: "sample", embeddingModels: [])
        let long = InferenceCapabilities(chatModel: "sample", embeddingModels: [], extended: true)
        let prefix = InferenceCapabilities(chatModel: "sample", embeddingModels: [], extended: true, prefix: true)
        #expect(prefix.operations == long.operations + ["prefixCapabilities"])
        #expect(!InferenceResult.capabilities(normal).isValid(for: op))
        #expect(!InferenceResult.capabilities(long).isValid(for: op))
        #expect(InferenceResult.capabilities(prefix).isValid(for: op))
        #expect(!InferenceResult.capabilities(prefix).isValid(for: .extendedCapabilities(model: "sample")))
        #expect(!InferenceResult.capabilities(prefix).isValid(for: .prefixCapabilities(model: "other")))
    }
}
