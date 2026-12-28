enum MuseStateBudget {
    static func validate(sizes: [Int], maximumBuffer: Int, allocated: Int, recommended: UInt64) throws {
        guard allocated >= 0, UInt64(allocated) <= recommended else { throw MuseInferenceError.insufficientMemory }
        var remaining = recommended - UInt64(allocated)
        for size in sizes {
            guard size > 0, size <= maximumBuffer, UInt64(size) <= remaining else {
                throw MuseInferenceError.insufficientMemory
            }
            remaining -= UInt64(size)
        }
    }
}
