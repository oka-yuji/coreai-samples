import Foundation
import ToolContract

struct InferenceBackend: Sendable {
    let capabilities: @Sendable () async throws -> InferenceCapabilities
    let load: @Sendable (InferenceOperation) async throws -> InferenceModel
}
