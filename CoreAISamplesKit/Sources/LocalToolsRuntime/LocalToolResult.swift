public enum LocalToolResult: Equatable, Sendable {
    case text(String)
    case category(String)
    case vector([Float])
    case failure(LocalToolFailure)
}
