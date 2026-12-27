import CoreAI

struct MuseEntry: Sendable {
    let descriptor: InferenceFunctionDescriptor
    let function: InferenceFunction
    let features: NDArrayDescriptor
    let logits: NDArrayDescriptor?
    private let input: NDArrayDescriptor
    private let position: NDArrayDescriptor

    init(_ model: AIModel, _ name: String) throws {
        guard name == "main" || name == "prefill",
            model.functionNames.contains(name),
            let d = model.functionDescriptor(for: name),
            Set(d.stateNames) == ["keyCache", "valueCache", "slidingKeyCache", "slidingValueCache"],
            Set(d.inputNames) == ["input_ids", "position_ids"],
            Set(d.outputNames) == (name == "main" ? ["logits", "taps"] : ["taps"]),
            case .ndArray(let ids) = d.inputDescriptor(of: "input_ids"),
            case .ndArray(let positions) = d.inputDescriptor(of: "position_ids"),
            ids.shape == [1, -1], positions.shape == [1, -1],
            ids.scalarType == .int32, positions.scalarType == .int32,
            case .ndArray(let taps) = d.outputDescriptor(of: "taps"),
            taps.shape == [1, -1, 33280], taps.scalarType == .float16
        else { throw MuseInferenceError.invalidModel }
        if name == "main" {
            guard case .ndArray(let scores) = d.outputDescriptor(of: "logits"),
                scores.shape == [1, -1, 202048], scores.scalarType == .float16
            else { throw MuseInferenceError.invalidModel }
            logits = scores
        } else {
            logits = nil
        }
        for key in d.stateNames {
            let expected = key.hasPrefix("sliding") ? [39, 1, 2, 2048, 128] : [13, 1, 2, -1, 128]
            guard case .ndArray(let spec) = d.stateDescriptor(of: key),
                spec.shape == expected, spec.scalarType == .float16
            else { throw MuseInferenceError.invalidModel }
        }
        guard let loaded = try model.loadFunction(named: name) else { throw MuseInferenceError.invalidModel }
        descriptor = d
        function = loaded
        input = ids
        position = positions
        features = taps
    }

    func validatePair(_ fill: MuseEntry) throws {
        guard logits != nil, fill.logits == nil else { throw MuseInferenceError.invalidModel }
        for name in descriptor.stateNames {
            guard case .ndArray(let mainState) = descriptor.stateDescriptor(of: name),
                case .ndArray(let fillState) = fill.descriptor.stateDescriptor(of: name), mainState == fillState
            else { throw MuseInferenceError.invalidModel }
        }
    }

    func vector(_ ids: ArraySlice<Int32>) throws -> NDArray {
        var data = NDArray(descriptor: input.resolvingDynamicDimensions([1, ids.count]))
        guard data.interleaveLayout == nil, data.strides.last == 1 else { throw MuseInferenceError.invalidModel }
        data.mutableView(as: Int32.self).withUnsafeMutablePointer { ptr, _, _ in
            for (i, id) in ids.enumerated() { ptr[i] = id }
        }
        return data
    }

    func positions(_ count: Int) throws -> NDArray {
        guard (1...MuseContextWindow.maximum.rawValue).contains(count) else { throw MuseInferenceError.invalidRequest }
        var data = NDArray(descriptor: position.resolvingDynamicDimensions([1, count]))
        guard data.interleaveLayout == nil, data.strides.last == 1 else { throw MuseInferenceError.invalidModel }
        data.mutableView(as: Int32.self).withUnsafeMutablePointer { output, _, _ in
            for i in 0..<count { output[i] = Int32(i) }
        }
        return data
    }
}
