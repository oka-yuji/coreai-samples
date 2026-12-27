public enum MuseContextWindow: Int, Sendable {
    case standard = 32_768
    case expanded = 131_072
    case maximum = 1_048_576

    func capacity(inputCount: Int, limit: Int) throws -> Int {
        guard inputCount <= rawValue - limit else { throw MuseInferenceError.contextExceeded }
        var capacity = 8192
        while capacity < inputCount + limit { capacity *= 2 }
        return capacity
    }

    static func prefillCount(at start: Int, until end: Int) -> Int {
        var width = end < standard.rawValue ? 128 : 1024
        while (start + width) * 32 * width > Int(Int32.max) { width /= 2 }
        return min(width, 2048 - start % 2048, end - start)
    }
}
