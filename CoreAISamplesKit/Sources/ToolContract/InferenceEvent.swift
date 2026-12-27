import Foundation

public struct InferenceEvent: Codable, Sendable, Equatable {
    public let version: Int
    public let id: UUID
    public let sequence: Int
    public let result: InferenceResult

    package init(id: UUID, sequence: Int, result: InferenceResult) {
        version = 2
        self.id = id
        self.sequence = sequence
        self.result = result
    }
}
