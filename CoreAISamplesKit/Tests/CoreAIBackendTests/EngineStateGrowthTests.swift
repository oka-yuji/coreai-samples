import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct EngineStateGrowthTests {
    typealias KeyLayout = (rowPadding: Int, elementStride: Int)

    struct Placement: Sendable, CustomTestStringConvertible {
        let shape: [Int]
        let strides: [Int]
        let grown: [Int]
        let dim: Int
        let width: Int
        let storage: Int
        let overrun: Int

        var testDescription: String { "shape \(shape), strides \(strides), \(8 * width)-bit" }
    }

    static let placements = [
        Placement(
            shape: [2, 4, 3], strides: [12, 3, 1], grown: [24, 3, 1], dim: 1, width: 2, storage: 48, overrun: 0),
        Placement(
            shape: [2, 4, 3], strides: [20, 5, 1], grown: [40, 5, 1], dim: 1, width: 2, storage: 76, overrun: 4),
        Placement(
            shape: [2, 4, 3], strides: [24, 6, 2], grown: [48, 6, 2], dim: 1, width: 2, storage: 94, overrun: 2),
        Placement(
            shape: [2, 4, 3], strides: [28, 7, 2], grown: [56, 7, 2], dim: 1, width: 2, storage: 108, overrun: 4),
        Placement(
            shape: [2, 2, 4, 3], strides: [40, 20, 5, 1], grown: [80, 40, 5, 1], dim: 2, width: 4, storage: 312,
            overrun: 8),
        Placement(shape: [4, 2], strides: [4, 1], grown: [4, 1], dim: 0, width: 4, storage: 56, overrun: 8),
    ]

    private static func rows(_ history: [Int32]) -> [[Float16]] {
        var rows: [[Float16]] = []
        var sum = 0
        var trail = 0
        for (position, token) in history.map({ Int($0) }).enumerated() {
            sum += 13 * token + 8
            trail = (3 * trail + position + 1) % 509
            rows.append((0..<7).map { Float16((sum + 17 * trail + 23 * $0) % 1009) })
        }
        return rows
    }

    private static func keys(_ history: [Int32], layer: Int) -> [Int] {
        history.flatMap { token in (0..<3).map { 3 * Int(token) + 5 * layer + $0 } }
    }

    private static func keyValueRange(_ history: [Int32]) -> [Int] {
        (0..<2).flatMap { Self.keys(history, layer: $0) }
            + history.flatMap { token in (0..<2).map { 7 * Int(token) + $0 } }
    }

    private static func indices(_ shape: [Int]) -> [[Int]] {
        shape.reduce([[]]) { partial, count in partial.flatMap { prefix in (0..<count).map { prefix + [$0] } } }
    }

    private static func offset(_ index: [Int], _ strides: [Int]) -> Int {
        zip(index, strides).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private static func contiguous(_ shape: [Int]) -> [Int] {
        shape.indices.map { shape[($0 + 1)...].reduce(1, *) }
    }

    private static func bytes(_ array: NDArray) -> [UInt8] {
        let count = array.rawView().bytes.byteCount
        return array.rawView().withUnsafeBytes { pointer, _, _ in
            (0..<count).map { pointer.load(fromByteOffset: $0, as: UInt8.self) }
        }
    }

    private static func values(_ array: NDArray) throws -> [Int] {
        let offsets = Self.indices(array.shape).map { Self.offset($0, array.strides) }
        let raw = array.rawView().withUnsafeBytes { pointer, _, _ in
            offsets.map { pointer.load(fromByteOffset: $0 * 2, as: Float16.self) }
        }
        return try raw.map { try #require(Int(exactly: $0)) }
    }

    private static func lastLogits(_ engine: Engine) throws -> [Float16] {
        try #require(engine.hasLogits)
        return engine.logits()
    }

    private static func expectKeys(_ engine: Engine, _ history: [Int32]) throws {
        for layer in 0..<2 {
            let copy = try engine.stateCopy("k", layer: layer, positions: 0..<history.count)
            #expect(copy.shape == [1, history.count, 3])
            #expect(try Self.values(copy) == Self.keys(history, layer: layer), Comment(rawValue: "layer \(layer)"))
        }
    }

    @Test(
        "The ranges that a growth copies lie inside the storage of the array before and after the growth, are as long in both and cover every element at its place in the grown array, while whole blocks of positions, as copied before, end past the storage before the growth by the padding after the last element, for contiguous, padded, spaced, and padded and spaced rows after one leading dimension, two or none",
        arguments: placements)
    func growthRangesStayInsideTheStorage(_ placement: Placement) {
        let type: NDArray.ScalarType = placement.width == 2 ? .float16 : .float32
        var shape = placement.shape
        shape[placement.dim] = 8
        let array = NDArray(shape: placement.shape, scalarType: type, strides: placement.strides)
        let grownArray = NDArray(shape: shape, scalarType: type, strides: placement.grown)
        let storage = array.rawView().bytes.byteCount
        let grownStorage = grownArray.rawView().bytes.byteCount
        #expect(storage == placement.storage)
        let ranges = StateBuffer.growthRanges(
            shape: placement.shape, strides: placement.strides, newStrides: placement.grown, dim: placement.dim,
            width: placement.width)
        for range in ranges {
            #expect(range.source.lowerBound >= 0 && range.source.upperBound <= storage)
            #expect(range.target.lowerBound >= 0 && range.target.upperBound <= grownStorage)
            #expect(range.source.count == range.target.count)
        }
        let width = placement.width
        for index in Self.indices(placement.shape) {
            let source = Self.offset(index, placement.strides) * width
            let target = Self.offset(index, placement.grown) * width
            let covered = ranges.contains { range in
                let shift = range.target.lowerBound - range.source.lowerBound
                return range.source.contains(source) && source + width <= range.source.upperBound
                    && target == source + shift
            }
            #expect(covered, Comment(rawValue: "element \(index)"))
        }
        let block = placement.shape[placement.dim] * placement.strides[placement.dim] * width
        let wholeBlocks = Self.indices(Array(placement.shape[..<placement.dim])).map { index in
            [Self.offset(index, placement.strides), Self.offset(index, placement.grown)].map {
                $0 * width..<$0 * width + block
            }
        }
        #expect(wholeBlocks.map { $0[0].upperBound }.max() == storage + placement.overrun)
        #expect((ranges.map { [$0.source, $0.target] } == wholeBlocks) == (placement.overrun == 0))
    }

    @Test(
        "Reading from a capacity of 4 across three growths, one after keeping part of a provisional read and one within a provisional read, leaves the state of both layers at every position and the logits that follow as the tokens give them, for contiguous, padded, spaced, and padded and spaced rows of the state",
        arguments: [(0, 1), (2, 1), (0, 2), (1, 2)] as [KeyLayout])
    func readingAcrossGrowthsFollowsTheTokens(_ layout: KeyLayout) async throws {
        let fake = EngineFake()
        let engine = fake.engine(capacity: 4, fixedState: false, keyLayout: layout)
        var history: [Int32] = [5, 9, 2]
        try await engine.prefill(history)
        #expect(engine.kvCapacity == 4)
        try await engine.prefill([3, 1, 8])
        history += [3, 1, 8]
        #expect(engine.kvCapacity == 8)
        try Self.expectKeys(engine, history)
        #expect(try Self.lastLogits(engine) == Self.rows(history).last)
        try await engine.readProvisionally([0, 6])
        try engine.keep(1)
        history.append(0)
        try await engine.prefill([4, 1])
        history += [4, 1]
        #expect(engine.kvCapacity == 16)
        try Self.expectKeys(engine, history)
        #expect(try Self.lastLogits(engine) == Self.rows(history).last)
        try await engine.readProvisionally([2, 6, 3, 5, 6, 1, 0, 4])
        #expect(engine.kvCapacity == 32)
        try engine.keep(3)
        history += [2, 6, 3]
        try Self.expectKeys(engine, history)
        try await engine.step(5)
        #expect(fake.keyValueRanges.last == Self.keyValueRange(history))
        history.append(5)
        #expect(try Self.lastLogits(engine) == Self.rows(history).last)
        try Self.expectKeys(engine, history)
    }

    @Test(
        "Growing a contiguous state whose positions follow one leading dimension, two or none puts into the grown array the bytes that copying whole blocks of positions put there before",
        arguments: [([2, 4, 3], 1, 2), ([1, 2, 4, 3], 2, 4), ([4, 2], 0, 4)] as [([Int], Int, Int)])
    func contiguousGrowthCopiesWholeBlocks(shape: [Int], dim: Int, width: Int) {
        var state = StateBuffer(
            name: "k", scalarType: width == 2 ? .float16 : .float32, sequenceDim: dim, shape: shape
        ) { shape in (Self.contiguous(shape), shape.reduce(width, *)) }
        let count = state.array.rawView().bytes.byteCount
        state.withMutableBytes { pointer in
            for index in 0..<count {
                pointer.storeBytes(of: UInt8(truncatingIfNeeded: 7 * index + 3), toByteOffset: index, as: UInt8.self)
            }
        }
        let before = Self.bytes(state.array)
        state.grow(to: 8)
        let after = Self.bytes(state.array)
        var grown = shape
        grown[dim] = 8
        #expect(before.count == shape.reduce(width, *))
        #expect(after.count == grown.reduce(width, *))
        let block = shape[dim] * Self.contiguous(shape)[dim] * width
        for index in Self.indices(Array(shape[..<dim])) {
            let from = Self.offset(index, Self.contiguous(shape)) * width
            let to = Self.offset(index, Self.contiguous(grown)) * width
            #expect(after[to..<to + block] == before[from..<from + block], Comment(rawValue: "block \(index)"))
        }
    }
}
