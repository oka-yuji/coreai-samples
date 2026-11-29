enum EngineReadState {
    case normal
    case provisional(ProvisionalRead)
    case needsReset

    func requireNormal() throws(ProvisionalReadError) {
        switch self {
        case .normal: return
        case .provisional: throw .inProgress
        case .needsReset: throw .needsReset
        }
    }

    func provisionalRead() throws(ProvisionalReadError) -> ProvisionalRead {
        switch self {
        case .normal: throw .notInProgress
        case .provisional(let read): return read
        case .needsReset: throw .needsReset
        }
    }
}
