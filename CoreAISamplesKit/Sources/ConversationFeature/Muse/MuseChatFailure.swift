public enum MuseChatFailure: Equatable, Sendable {
    case invalidInput
    case contextLimit
    case unfinished
    case unavailable
    case inference
}
