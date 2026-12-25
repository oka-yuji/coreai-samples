import ConversationFeature
import FeatureStore
import Foundation
import Testing

struct MuseChatTests {
    private let url = URL(filePath: "fixture")

    @Test("Only completed answers enter the next Muse prompt with the selected reasoning effort")
    func completedTurns() {
        var state = MuseChatState()
        _ = MuseChatFeature.reduce(&state, .edit("   "))
        #expect(MuseChatFeature.reduce(&state, .send(url, effort: "low")).isEmpty)
        _ = MuseChatFeature.reduce(&state, .edit("  first\n"))
        let first = MuseChatFeature.reduce(&state, .send(url, effort: "low"))
        #expect(first == [.run(.respond(url, history: [], prompt: "  first\n", effort: "low"), id: nil)])
        #expect(MuseChatFeature.reduce(&state, .send(url, effort: "high")).isEmpty)
        _ = MuseChatFeature.reduce(&state, .edit("ignored"))
        _ = MuseChatFeature.reduce(&state, .received("one", outputCount: 5))
        #expect(state.draft.isEmpty)
        _ = MuseChatFeature.reduce(&state, .edit("second"))
        let second = MuseChatFeature.reduce(&state, .send(url, effort: "xhigh"))
        let history = [MuseExchange(question: "  first\n", answer: "one", outputCount: 5)]
        #expect(second == [.run(.respond(url, history: history, prompt: "second", effort: "xhigh"), id: nil)])
        _ = MuseChatFeature.reduce(&state, .failed(.unfinished))
        #expect(state.exchanges == history)
        #expect(state.draft == "second")
        #expect(state.canSend && !state.isLoaded)
    }

    @Test("Stopping waits for release, ignores late answers and keeps the unsent draft")
    func stop() {
        var state = MuseChatState()
        _ = MuseChatFeature.reduce(&state, .edit("hello"))
        _ = MuseChatFeature.reduce(&state, .send(url, effort: "medium"))
        let stop = MuseChatFeature.reduce(&state, .end)
        #expect(stop == [.cancelAll, .run(.close, id: nil)])
        #expect(MuseChatFeature.reduce(&state, .end).isEmpty)
        _ = MuseChatFeature.reduce(&state, .received("late", outputCount: 1))
        _ = MuseChatFeature.reduce(&state, .failed(.inference))
        #expect(state.phase == .stopping && state.exchanges.isEmpty && state.failure == nil)
        _ = MuseChatFeature.reduce(&state, .stopped)
        #expect(state.canSend && state.draft == "hello")
        _ = MuseChatFeature.reduce(&state, .send(url, effort: "high"))
        _ = MuseChatFeature.reduce(&state, .received("answer", outputCount: 3))
        #expect(state.isLoaded)
        #expect(MuseChatFeature.reduce(&state, .reset) == [.cancelAll, .run(.close, id: nil)])
        #expect(state.exchanges.isEmpty)
    }
}
