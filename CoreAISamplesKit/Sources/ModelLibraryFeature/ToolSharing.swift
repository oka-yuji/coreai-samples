import FeatureStore

public enum ToolSharing: Feature {
    public enum Status: Sendable {
        case off, on, approval, unsigned, unavailable
    }

    public struct State: Sendable, Equatable {
        public fileprivate(set) var status: Status?
        public fileprivate(set) var pending: Effect?
        public fileprivate(set) var failed = false
        public init() {}
    }

    public enum Action: Sendable {
        case request(Effect)
        case finished(Effect, Status, Bool)
    }

    public enum Effect: Sendable, Equatable {
        case inspect, enable, disable, settings
    }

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
