import CoreAI

enum Selection {
    static func greedy(_ scores: UnsafeBufferPointer<Float16>) throws -> Int32 {
        guard !scores.isEmpty else { throw RunError.invalidRequest }
        var best = -Float16.infinity
        var selected: Int32 = 0
        for (index, score) in scores.enumerated() {
            guard score.isFinite else { throw RunError.nonfinite }
            if score > best {
                best = score
                selected = Int32(index)
            }
        }
        return selected
    }

    static func next(_ logits: NDArray) throws -> Int32 {
        guard logits.shape == [1, 1, 202048], logits.strides.last == 1, logits.interleaveLayout == nil else {
            throw RunError.mismatch("logits")
        }
        return try logits.view(as: Float16.self).withUnsafePointer { ptr, _, _ in
            try greedy(UnsafeBufferPointer(start: ptr, count: 202048))
        }
    }
}
