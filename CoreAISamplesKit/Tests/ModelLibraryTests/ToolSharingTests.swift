import FeatureStore
import ModelLibraryFeature
import Testing

struct ToolSharingTests {
    @Test("UI2 Inspecting the current status never enables sharing and repeated actions are ignored")
    func manualEnablement() {
        var state = ToolSharing.State()
        #expect(ToolSharing.reduce(&state, .request(.inspect)) == [.run(.inspect, id: nil)])
        #expect(ToolSharing.reduce(&state, .request(.enable)).isEmpty)
        #expect(ToolSharing.reduce(&state, .finished(.inspect, .off, false)).isEmpty)
        #expect(ToolSharing.reduce(&state, .request(.enable)) == [.run(.enable, id: nil)])
        #expect(ToolSharing.reduce(&state, .finished(.inspect, .off, false)).isEmpty)
        #expect(state.pending == .enable)
        _ = ToolSharing.reduce(&state, .finished(.enable, .approval, false))
        #expect(state.status == .approval)
        #expect(ToolSharing.reduce(&state, .request(.disable)) == [.run(.disable, id: nil)])
        _ = ToolSharing.reduce(&state, .finished(.disable, .off, false))
        #expect(state.status == .off)
    }
}
