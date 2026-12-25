import Foundation

public enum MuseChatEffect: Equatable, Sendable {
    case respond(URL, history: [MuseExchange], prompt: String, effort: String)
    case close
}
