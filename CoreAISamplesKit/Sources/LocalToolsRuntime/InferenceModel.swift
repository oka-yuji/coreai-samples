import Foundation
import ToolContract

struct InferenceModel: Sendable {
    let key: String
    let run: @Sendable (InferenceOperation, @escaping @Sendable (String) -> Void) async throws -> InferenceResult
    let close: @Sendable () async -> Void
}
