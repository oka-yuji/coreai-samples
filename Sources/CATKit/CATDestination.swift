public enum CATDestination: Equatable, Sendable {
    case shared
    case embedded(service: String)

    var identifier: String {
        switch self {
        case .shared: "com.coreai-samples.DemoApp"
        case .embedded(let service): service
        }
    }
}
