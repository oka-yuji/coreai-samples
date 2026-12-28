public enum MuseInputProgress: Equatable, Sendable {
    case preparing
    case reading(processed: Int, total: Int)
    case generating
}
