public enum MuseContextWindow: Int, Sendable {
    case standard = 32_768
    case expanded = 131_072
    case maximum = 1_048_576

    func capacity(inputCount: Int, limit: Int) throws -> Int {
        guard inputCount <= rawValue - limit else { throw MuseInferenceError.contextExceeded }
        let needed = inputCount + limit
        if needed <= 8192 { return 8192 }
        if needed <= 16_384 { return 16_384 }
        if needed <= Self.standard.rawValue { return Self.standard.rawValue }
        return (needed + 2047) / 2048 * 2048
    }

    static func prefillCount(at start: Int, until end: Int) -> Int {
        var width = end < standard.rawValue ? 128 : 1024
        while (start + width) * 32 * width > Int(Int32.max) { width /= 2 }
        return min(width, 2048 - start % 2048, end - start)
    }
}
