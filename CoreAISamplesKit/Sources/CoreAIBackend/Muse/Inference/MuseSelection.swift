enum MuseSelection {
    static func greedy(_ scores: UnsafeBufferPointer<Float16>) throws -> Int32 {
        guard !scores.isEmpty else { throw MuseInferenceError.invalidPrediction }
        var best = -Float16.infinity
        var selected: Int32 = 0
        for (index, score) in scores.enumerated() {
            guard score.isFinite else { throw MuseInferenceError.invalidPrediction }
            if score > best {
                best = score
                selected = Int32(index)
            }
        }
        return selected
    }
}
