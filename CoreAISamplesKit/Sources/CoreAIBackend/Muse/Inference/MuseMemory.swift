import CoreAI
import Metal

struct MuseMemory: MuseDecoding {
    private let main: MuseEntry
    private let prefill: MuseEntry
    private var key: NDArray
    private var value: NDArray
    private var ringKey: NDArray
    private var ringValue: NDArray
    private var snapshot: MuseRingSnapshot?

    init(main: MuseEntry, prefill: MuseEntry, capacity: Int) throws {
        self.main = main
        self.prefill = prefill
        let d = main.descriptor
        guard (8192...MuseContextWindow.maximum.rawValue).contains(capacity),
            let device = MTLCreateSystemDefaultDevice()
        else { throw MuseInferenceError.invalidRequest }
        func descriptor(_ name: String) throws -> NDArrayDescriptor {
            guard case .ndArray(let spec) = d.stateDescriptor(of: name), spec.scalarType == .float16 else {
                throw MuseInferenceError.invalidModel
            }
            let resolved = spec.resolvingDynamicDimensions(spec.shape.map { $0 < 0 ? capacity : $0 })
            let wanted = resolved.shape.reduce(1, *) * MemoryLayout<Float16>.stride
            guard resolved.minimumByteCount >= wanted else { throw MuseInferenceError.invalidModel }
            return resolved
        }
        let keys = try descriptor("keyCache")
        let values = try descriptor("valueCache")
        let ringKeys = try descriptor("slidingKeyCache")
        let ringValues = try descriptor("slidingValueCache")
        try MuseStateBudget.validate(
            sizes: [keys, values, ringKeys, ringValues].map { $0.minimumByteCount },
            maximumBuffer: device.maxBufferLength, allocated: device.currentAllocatedSize,
            recommended: device.recommendedMaxWorkingSetSize)
        func make(_ resolved: NDArrayDescriptor) throws -> NDArray {
            try Task.checkCancellation()
            var a = NDArray(descriptor: resolved)
            guard a.interleaveLayout == nil, a.strides.last == 1,
                a.strides[3] == 128, a.strides[2] == a.shape[3] * 128,
                a.strides[0] == 2 * a.strides[2]
            else { throw MuseInferenceError.invalidModel }
            a.mutableRawView().withUnsafeMutableBytes { raw, _, _ in
                _ = raw.initializeMemory(as: UInt8.self, repeating: 0, count: resolved.minimumByteCount)
            }
            return a
        }
        key = try make(keys)
        value = try make(values)
        ringKey = try make(ringKeys)
        ringValue = try make(ringValues)
    }

    mutating func preserve() -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(),
            (try? MuseStateBudget.validate(
                sizes: [ringKey.shape[0] * 2 * 2048 * 256, ringValue.shape[0] * 2 * 2048 * 256],
                maximumBuffer: device.maxBufferLength, allocated: device.currentAllocatedSize,
                recommended: device.recommendedMaxWorkingSetSize)) != nil
        else { return false }
        snapshot = MuseRingSnapshot(keys: ringKey, values: ringValue)
        return snapshot != nil
    }

    mutating func rewind(to position: Int) -> Bool {
        defer { snapshot = nil }
        guard let snapshot, position.isMultiple(of: 2048),
            MuseRingSnapshot.clearTail(&key, from: position), MuseRingSnapshot.clearTail(&value, from: position)
        else { return false }
        return snapshot.restore(keys: &ringKey, values: &ringValue)
    }

    mutating func evaluate(_ ids: ArraySlice<Int32>, endingAt end: Int, prefill: Bool) async throws -> Int32? {
        let entry = prefill ? self.prefill : main
        try Task.checkCancellation()
        guard (1...2048).contains(ids.count), end <= key.shape[3], end >= ids.count,
            (end - ids.count) % 2048 + ids.count <= 2048, entry.logits == nil || ids.count == 1
        else { throw MuseInferenceError.invalidRequest }
        let inputs = try ["input_ids": entry.vector(ids), "position_ids": entry.positions(end)]
        var states = InferenceFunction.MutableViews()
        states.insert(&key, for: "keyCache")
        states.insert(&value, for: "valueCache")
        states.insert(&ringKey, for: "slidingKeyCache")
        states.insert(&ringValue, for: "slidingValueCache")
        var taps = NDArray(descriptor: entry.features.resolvingDynamicDimensions([1, ids.count, 33280]))
        var views = InferenceFunction.MutableViews()
        views.insert(&taps, for: "taps")
        guard let spec = entry.logits else {
            _ = try await entry.function.run(inputs: inputs, states: states, outputViews: views)
            try Task.checkCancellation()
            return nil
        }
        var scores = NDArray(descriptor: spec.resolvingDynamicDimensions([1, 1, 202048]))
        views.insert(&scores, for: "logits")
        _ = try await entry.function.run(inputs: inputs, states: states, outputViews: views)
        try Task.checkCancellation()
        guard scores.interleaveLayout == nil, scores.strides.last == 1, scores.strides[1] >= 202048 else {
            throw MuseInferenceError.invalidModel
        }
        return try scores.view(as: Float16.self).withUnsafePointer { ptr, _, _ in
            try MuseSelection.greedy(UnsafeBufferPointer(start: ptr, count: 202048))
        }
    }
}
