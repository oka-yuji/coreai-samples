import Foundation
import ToolContract

struct InferenceModel: Sendable {
    let key: String
    let run: @Sendable (InferenceRequest, InferenceUpdates) async throws -> InferenceResult
    let close: @Sendable () async -> Void
}
