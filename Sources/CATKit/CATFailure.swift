public enum CATFailure: String, Error, Sendable {
    case disconnected, unavailable, invalid, busy, failed, cancelled, timeout
}
