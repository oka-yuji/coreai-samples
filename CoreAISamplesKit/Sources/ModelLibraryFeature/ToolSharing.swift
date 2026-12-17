import FeatureStore

public enum ToolSharing: Feature {
    public typealias State = ToolSharingState
    public typealias Action = ToolSharingAction
    public typealias Effect = ToolSharingEffect
    public typealias Status = ToolSharingStatus
    public typealias EffectID = Never

    public static func reduce(_ state: inout State, _ action: Action) -> [Command<Effect, Never>] {
        switch action {
        case .request(let operation):
            guard state.pending == nil else { return [] }
            switch (operation, state.status) {
            case (.inspect, _), (.enable, .off), (.disable, .approval), (.disable, .on), (.settings, .approval):
                state.pending = operation
                return [.run(operation, id: nil)]
            default: return []
            }
        case .finished(let operation, let status, let failure):
            guard state.pending == operation else { return [] }
            state.pending = nil
            state.status = status
            state.failed = failure
            return []
        }
    }
}
