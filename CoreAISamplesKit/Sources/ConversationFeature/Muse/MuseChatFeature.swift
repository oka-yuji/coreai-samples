import FeatureStore
import Foundation

public enum MuseChatFeature: Feature {
    public typealias State = MuseChatState
    public typealias Action = MuseChatAction
    public typealias Effect = MuseChatEffect
    public typealias EffectID = Never

    public static func reduce(_ state: inout State, _ action: Action) -> [Command<Effect, Never>] {
        switch action {
        case .edit(let draft):
            guard state.phase == .idle else { return [] }
            state.draft = draft
            state.failure = nil
        case .send(let url, let effort):
            guard state.canSend else { return [] }
            state.phase = .responding
            state.failure = nil
            return [.run(.respond(url, history: state.exchanges, prompt: state.draft, effort: effort), id: nil)]
        case .received(let text, let count):
            guard state.phase == .responding else { return [] }
            state.exchanges.append(MuseExchange(question: state.draft, answer: text, outputCount: count))
            state.draft = ""
            state.phase = .idle
            state.isLoaded = true
        case .failed(let failure):
            guard state.phase == .responding else { return [] }
            state.failure = failure
            state.phase = .idle
            state.isLoaded = false
        case .end, .reset:
            if case .reset = action {
                state.exchanges = []
                state.draft = ""
                state.failure = nil
            }
            guard state.phase != .stopping, state.phase == .responding || state.isLoaded else { return [] }
            state.phase = .stopping
            return [.cancelAll, .run(.close, id: nil)]
        case .stopped:
            guard state.phase == .stopping else { return [] }
            state.phase = .idle
            state.isLoaded = false
        }
        return []
    }
}
