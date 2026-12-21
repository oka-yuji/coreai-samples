enum RunError: Error, Equatable {
    case mismatch(String)
    case invalidRequest
    case unsupportedPrediction(Int32)
    case generationFinished
    case nonfinite
    case injected
}
