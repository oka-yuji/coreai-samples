enum MuseGenerationEnd {
    static func exhausted(_ tokens: [Int32]) -> MuseInferenceError {
        let length = 1024
        guard tokens.count >= length, let last = tokens.last else { return .incompleteResponse }
        return tokens.suffix(length).allSatisfy { $0 == last } ? .repeatedPrediction : .incompleteResponse
    }
}
