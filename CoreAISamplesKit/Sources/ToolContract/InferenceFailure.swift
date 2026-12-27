public enum InferenceFailure: String, Error, Codable, Sendable {
    case invalid, unsupported, notInstalled, versionMismatch, busy, limitExceeded
    case cancelled, deadline, invalidOutput, failed, memoryPressure, deliveryUnknown, unauthorized
}
