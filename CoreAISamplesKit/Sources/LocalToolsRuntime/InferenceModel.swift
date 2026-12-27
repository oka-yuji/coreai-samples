import Foundation
import ToolContract

struct InferenceModel: Sendable {
    let key: String
    let run: @Sendable (InferenceOperation, InferenceUpdates) async throws -> InferenceResult
    let close: @Sendable () async -> Void
}
