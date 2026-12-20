public enum LocalToolFailure: String, Error, Sendable {
    case unavailable
    case invalid
    case busy
    case cancelled
    case failed
}
