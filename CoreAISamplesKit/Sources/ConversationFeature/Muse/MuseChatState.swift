import Foundation

public struct MuseChatState: Equatable, Sendable {
    public internal(set) var phase: MuseChatPhase = .idle
    public internal(set) var draft = ""
    public internal(set) var exchanges: [MuseExchange] = []
    public internal(set) var failure: MuseChatFailure?
    public internal(set) var isLoaded = false

    public init() {}

    public var canSend: Bool {
        phase == .idle && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
