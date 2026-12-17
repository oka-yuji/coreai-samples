public enum CATModelError: Error, Equatable, Sendable {
    case unavailable
    case installed
    case invalid
    case inUse
    case insufficientSpace
    case cancelled
}
