import CoreAI
import Foundation
import Testing

@testable import CoreAIBackend

struct MuseRingSnapshotTests {
    private func array(_ byte: UInt8, capacity: Int = 2048) -> NDArray {
        var value = NDArray(shape: [2, 1, 2, capacity, 128], scalarType: .float16)
        fill(&value, byte: byte)
        return value
    }

    private func fill(_ value: inout NDArray, byte: UInt8) {
        let count = value.shape.reduce(2, *)
        value.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
            _ = raw.initializeMemory(as: UInt8.self, repeating: byte, count: count)
        }
    }

    private func bytes(_ value: NDArray) -> Data {
        let count = value.shape.reduce(2, *)
        return value.rawView().withUnsafeBytes { raw, _, _ in Data(bytes: raw, count: count) }
    }

    @Test("Restoring the local ring replaces both sets of values after they wrap")
    func ring() throws {
        var keys = array(7)
        var values = array(9)
        let saved = try #require(MuseRingSnapshot(keys: keys, values: values))
        fill(&keys, byte: 41)
        fill(&values, byte: 39)
        #expect(saved.restore(keys: &keys, values: &values))
        #expect(bytes(keys) == bytes(array(7)))
        #expect(bytes(values) == bytes(array(9)))
        var smaller = array(5, capacity: 1024)
        #expect(!saved.restore(keys: &keys, values: &smaller))
        #expect(MuseRingSnapshot(keys: keys, values: smaller) == nil)
    }

    @Test("Rewinding removes every global head's tail without changing the saved rows")
    func rewind() {
        var values = array(17, capacity: 6144)
        #expect(MuseRingSnapshot.clearTail(&values, from: 4096))
        var expected = Data()
        for _ in 0..<4 {
            expected.append(Data(repeating: 17, count: 4096 * 256))
            expected.append(Data(repeating: 0, count: 2048 * 256))
        }
        #expect(bytes(values) == expected)
        #expect(!MuseRingSnapshot.clearTail(&values, from: 6144))
        #expect(!MuseRingSnapshot.clearTail(&values, from: -1))
    }
}
