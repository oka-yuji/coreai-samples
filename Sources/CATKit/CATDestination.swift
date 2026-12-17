public enum CATDestination: Equatable, Sendable {
    case shared
    case embedded(service: String)
}
