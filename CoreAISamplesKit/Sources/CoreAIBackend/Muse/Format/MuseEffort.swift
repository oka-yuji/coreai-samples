public enum MuseEffort: String, Sendable, CaseIterable {
    case low
    case medium
    case high
    case xhigh

    var strength: Int {
        switch self {
        case .low: 8
        case .medium: 32
        case .high: 256
        case .xhigh: 512
        }
    }
}
