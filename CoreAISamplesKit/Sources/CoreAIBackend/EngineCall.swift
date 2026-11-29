struct EngineCall: Equatable {
    let usesPrefillFunction: Bool
    let tokenCount: Int
    let end: Int
    let writesLogits: Bool
}
