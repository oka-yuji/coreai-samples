import CATKit
import Foundation
import Testing
import ToolContract

struct InferenceContractTests {
    private let sources = ["obs-1": "A display test failed."]

    @Test("Only complete, single and grounded proposals cross the service boundary")
    func decisions() throws {
        let candidate =
            #"{"decision":"candidate","sourceIDs":["obs-1"],"reason":"Failure","change":"Fix","effect":"Stable","scope":"Tests","acceptance":["Pass"]}"#
        let result = try InferenceProposal.parse(candidate, sources: sources)
        #expect(result.decision == .candidate && result.acceptance == ["Pass"])
        for decision in ["skip", "needsDecision"] {
            let text = #"{"decision":"\#(decision)","sourceIDs":["obs-1"],"reason":"No change"}"#
            #expect(try InferenceProposal.parse(text, sources: sources).decision.rawValue == decision)
        }
        for invalid in [
            "", String(candidate.dropLast()), "[\(candidate),\(candidate)]", candidate + candidate,
            candidate.replacingOccurrences(of: "obs-1", with: "unknown"),
            candidate.replacingOccurrences(of: "Fix", with: "  "),
            candidate.replacingOccurrences(of: #""scope":"Tests","#, with: ""),
            candidate.replacingOccurrences(of: "candidate", with: "skip"),
            candidate.replacingOccurrences(of: "}", with: #","action":"run"}"#),
            candidate.replacingOccurrences(of: "}", with: #","change":"Again"}"#),
            candidate.replacingOccurrences(of: "}", with: ",}"),
            candidate.replacingOccurrences(of: "Pass", with: "<|control|>"),
        ] {
            #expect(throws: InferenceFailure.invalidOutput) { try InferenceProposal.parse(invalid, sources: sources) }
        }
    }

    @Test("Operation defaults, limits, purposes and identifiers survive the versioned wire format")
    func contract() throws {
        let id = UUID()
        let request = InferenceRequest(id: id, operation: .chat(model: "sample", prompt: "Test"))
        let data = try JSONEncoder().encode(request)
        let message = try InferenceJSON.decode(InferenceRequest.self, from: data)
        try message.validate()
        #expect(message.operation == .chat(model: "sample", prompt: "Test", history: [], effort: .xhigh, limit: 4096))
        for level in InferenceEffort.allCases {
            let operation = InferenceOperation.propose(
                model: "sample", goal: "Test", observations: sources, effort: level)
            try InferenceRequest(id: id, operation: operation).validate()
        }
        let vector = [Float(1)] + Array(repeating: Float.zero, count: 767)
        let result = InferenceResult.embedding(model: "a", purpose: .query, vector: vector)
        #expect(result.isValid(for: .embed(model: "a", purpose: .query, text: "x")))
        #expect(!result.isValid(for: .embed(model: "b", purpose: .query, text: "x")))
        #expect(!result.isValid(for: .embed(model: "a", purpose: .document, text: "x")))
        #expect(
            !InferenceResult.embedding(model: "a", purpose: .query, vector: vector + vector).isValid(
                for: .embed(model: "a", purpose: .query, text: "x")))
        for op: InferenceOperation in [
            .chat(model: "a", prompt: "x", limit: 4097),
            .chat(model: "a", prompt: String(repeating: "x", count: 65_537)),
            .embed(model: "a", purpose: .document, text: String(repeating: "x", count: 8193)),
        ] {
            #expect(throws: InferenceFailure.limitExceeded) { try InferenceRequest(id: id, operation: op).validate() }
        }
        #expect(throws: InferenceFailure.invalid) {
            try InferenceRequest(id: id, operation: .propose(model: "a", goal: "x", observations: [:])).validate()
        }
    }

    @Test("Source identifiers must use the request alphabet even when Swift considers the spelling equivalent")
    func sourceAlphabet() throws {
        let records = ["K": "one"]
        let reply = #"{"decision":"skip","sourceIDs":["\u212a"],"reason":"done"}"#
        #expect(throws: InferenceFailure.invalidOutput) {
            try InferenceProposal.parse(reply, sources: records)
        }
        let plain = #"{"decision":"skip","sourceIDs":["K"],"reason":"done"}"#
        #expect(try InferenceProposal.parse(plain, sources: records).sourceIDs == ["K"])
    }
}
