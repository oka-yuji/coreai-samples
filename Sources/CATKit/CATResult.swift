public enum CATResult: Equatable, Sendable {
    case text(String)
    case category(CATCategory)
    case vector([Float])
    case failure(CATFailure)
}
