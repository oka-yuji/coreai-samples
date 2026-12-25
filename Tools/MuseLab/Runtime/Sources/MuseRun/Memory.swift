import CoreAI
import Foundation

struct Memory {
    var key: NDArray
    var value: NDArray
    var ringKey: NDArray
    var ringValue: NDArray

    init(_ d: InferenceFunctionDescriptor) throws {
        func make(_ name: String) throws -> NDArray {
            guard case .ndArray(let spec) = d.stateDescriptor(of: name), spec.scalarType == .float16 else {
                throw RunError.mismatch(name)
            }
            let resolved = spec.resolvingDynamicDimensions(spec.shape.map { $0 < 0 ? 8192 : $0 })
            var a = NDArray(descriptor: resolved)
            guard a.interleaveLayout == nil, a.strides.last == 1,
                a.strides[3] == 128, a.strides[2] == a.shape[3] * 128,
                a.strides[0] == 2 * a.strides[2]
            else { throw RunError.mismatch("stride") }
            a.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
                _ = raw.initializeMemory(as: UInt8.self, repeating: 0, count: resolved.minimumByteCount)
            }
            return a
        }
        key = try make("keyCache")
        value = try make("valueCache")
        ringKey = try make("slidingKeyCache")
        ringValue = try make("slidingValueCache")
    }

    func snapshot(_ d: InferenceFunctionDescriptor) throws -> Memory {
        var next = try Memory(d)
        func copy(_ a: NDArray, _ b: inout NDArray) {
            let count = a.shape.reduce(1, *) * 2
            a.rawView().withUnsafeBytes { source, _, _ in
                b.mutableRawView().withUnsafeMutableBytes { destination, _, _ in
                    destination.copyMemory(from: source, byteCount: count)
                }
            }
        }
        copy(key, &next.key)
        copy(value, &next.value)
        copy(ringKey, &next.ringKey)
        copy(ringValue, &next.ringValue)
        return next
    }

    func matches(_ path: String) throws -> Bool {
        for (tag, a) in [("k", key), ("v", value), ("rk", ringKey), ("rv", ringValue)] {
            let saved = try Data(contentsOf: URL(fileURLWithPath: path + "." + tag))
            guard saved.count == a.shape.reduce(1, *) * 2 else { throw RunError.mismatch("saved state") }
            let same = a.rawView().withUnsafeBytes { ptr, _, _ in
                saved.elementsEqual(UnsafeRawBufferPointer(start: ptr, count: saved.count))
            }
            if !same { return false }
        }
        return true
    }

    func dump(_ path: String) throws {
        for (tag, a) in [("k", key), ("v", value), ("rk", ringKey), ("rv", ringValue)] {
            let data = a.rawView().withUnsafeBytes { ptr, _, _ in Data(bytes: ptr, count: a.shape.reduce(1, *) * 2) }
            try data.write(to: URL(fileURLWithPath: path + "." + tag), options: .withoutOverwriting)
        }
    }

    mutating func step(_ entry: Entry, _ ids: ArraySlice<Int32>, _ total: Int) async throws -> NDArray? {
        try Task.checkCancellation()
        guard !ids.isEmpty, total <= 8192, total >= ids.count,
            (total - ids.count) % 2048 + ids.count <= 2048,
            entry.output == nil || total <= 2048 || ids.count == 1
        else { throw RunError.mismatch("write") }
        let inputs = try [
            "input_ids": entry.vector("input_ids", ids),
            "position_ids": entry.vector("position_ids", Array((0..<Int32(total)))[...]),
        ]
        var states = InferenceFunction.MutableViews()
        states.insert(&key, for: "keyCache")
        states.insert(&value, for: "valueCache")
        states.insert(&ringKey, for: "slidingKeyCache")
        states.insert(&ringValue, for: "slidingValueCache")
        if let spec = entry.output {
            let rows = spec.shape[1] < 0 ? ids.count : spec.shape[1]
            var y = NDArray(descriptor: spec.resolvingDynamicDimensions([1, rows, 202048]))
            var views = InferenceFunction.MutableViews()
            views.insert(&y, for: "logits")
            _ = try await entry.function.run(inputs: inputs, states: states, outputViews: views)
            try Task.checkCancellation()
            return y
        }
        _ = try await entry.function.run(inputs: inputs, states: states)
        try Task.checkCancellation()
        return nil
    }
}
