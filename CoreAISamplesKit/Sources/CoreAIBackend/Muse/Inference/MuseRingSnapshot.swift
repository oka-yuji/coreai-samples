import CoreAI
import Foundation

struct MuseRingSnapshot: Sendable {
    private let keys: Data
    private let values: Data

    init?(keys: NDArray, values: NDArray) {
        guard keys.shape == values.shape, let k = Self.length(keys), keys.shape[3] == 2048,
            let v = Self.length(values), k == v
        else { return nil }
        self.keys = keys.rawView().withUnsafeBytes { raw, _, _ in Data(bytes: raw, count: k) }
        self.values = values.rawView().withUnsafeBytes { raw, _, _ in Data(bytes: raw, count: v) }
    }

    private static func length(_ array: NDArray) -> Int? {
        let shape = array.shape
        guard shape.count == 5, (1...39).contains(shape[0]), shape[1] == 1, shape[2] == 2,
            (1...MuseContextWindow.maximum.rawValue).contains(shape[3]), shape[4] == 128,
            array.scalarType == .float16, array.interleaveLayout == nil, array.strides[4] == 1,
            array.strides[3] == 128, array.strides[2] == shape[3] * 128,
            array.strides[0] == 2 * array.strides[2]
        else { return nil }
        return shape[0] * 2 * shape[3] * 256
    }

    func restore(keys: inout NDArray, values: inout NDArray) -> Bool {
        guard keys.shape == values.shape, Self.length(keys) == self.keys.count, keys.shape[3] == 2048,
            Self.length(values) == self.values.count
        else { return false }
        keys.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
            self.keys.copyBytes(to: raw.assumingMemoryBound(to: UInt8.self), count: self.keys.count)
        }
        values.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
            self.values.copyBytes(to: raw.assumingMemoryBound(to: UInt8.self), count: self.values.count)
        }
        return true
    }

    static func clearTail(_ array: inout NDArray, from position: Int) -> Bool {
        guard length(array) != nil else { return false }
        let capacity = array.shape[3]
        guard (0..<capacity).contains(position) else { return false }
        let heads = array.shape[0] * 2
        array.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
            for head in 0..<heads {
                let offset = (head * capacity + position) * 256
                _ = raw.advanced(by: offset).initializeMemory(
                    as: UInt8.self, repeating: 0, count: (capacity - position) * 256)
            }
        }
        return true
    }
}
