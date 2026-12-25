public enum MuseInferenceError: Error, Equatable {
    case busy
    case closed
    case invalidRequest
    case invalidLimit
    case contextExceeded
    case invalidModel
    case invalidPrediction
    case incompleteResponse
}
