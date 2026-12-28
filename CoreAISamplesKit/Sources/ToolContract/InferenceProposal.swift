import Foundation

public struct InferenceProposal: Codable, Sendable, Equatable {
    public let decision: ProposalDecision
    public let sourceIDs: [String]
    public let reason: String
    public let change: String?
    public let effect: String?
    public let scope: String?
    public let acceptance: [String]?

    package func isValid(for sources: [String: String]) -> Bool {
        guard !sourceIDs.isEmpty, Set(sourceIDs).count == sourceIDs.count,
            sourceIDs.allSatisfy({ InferenceRequest.validID($0) && sources[$0] != nil }),
            InferenceRequest.validText(reason)
        else { return false }
        guard decision == .candidate else {
            return change == nil && effect == nil && scope == nil && acceptance == nil
        }
        guard let change, let effect, let scope, let acceptance, !acceptance.isEmpty else { return false }
        return ([change, effect, scope] + acceptance).allSatisfy(InferenceRequest.validText)
    }

    package static func parse(_ text: String, sources: [String: String]) throws -> Self {
        guard text.utf8.count <= 65_536,
            let result = try? InferenceJSON.decode(Self.self, from: Data(text.utf8)),
            result.isValid(for: sources)
        else { throw InferenceFailure.invalidOutput }
        return result
    }
}
