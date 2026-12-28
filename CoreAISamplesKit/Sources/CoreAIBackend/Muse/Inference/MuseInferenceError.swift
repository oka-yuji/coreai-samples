public enum MuseInferenceError: Error, Equatable {
    case busy
    case closed
    case invalidRequest
    case invalidLimit
    case contextExceeded
    case insufficientMemory
    case invalidModel
    case invalidPrediction
    case repeatedPrediction
    case emptyAnswer
    case incompleteResponse
}
