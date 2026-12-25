import Foundation

public enum MuseChatAction: Sendable {
    case edit(String)
    case send(URL, effort: String)
    case received(String, outputCount: Int)
    case failed(MuseChatFailure)
    case end
    case reset
    case stopped
}
