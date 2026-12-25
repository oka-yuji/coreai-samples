import CoreAI
import Foundation

struct Entry {
    let d: InferenceFunctionDescriptor
    let function: InferenceFunction
    let output: NDArrayDescriptor?

    init(_ model: AIModel, _ name: String) throws {
        guard let d = model.functionDescriptor(for: name), let f = try model.loadFunction(named: name) else {
            throw RunError.mismatch(name)
        }
        let names: Set<String> = ["keyCache", "valueCache", "slidingKeyCache", "slidingValueCache"]
        guard Set(d.stateNames) == names, Set(d.inputNames) == ["input_ids", "position_ids"],
            case .ndArray(let key) = d.stateDescriptor(of: "keyCache"),
            let layers = key.shape.first, [1, 13].contains(layers)
        else { throw RunError.mismatch(name) }
        for id in names {
            let shape = id.hasPrefix("sliding") ? [layers * 3, 1, 2, 2048, 128] : [layers, 1, 2, -1, 128]
            guard case .ndArray(let spec) = d.stateDescriptor(of: id), spec.shape == shape,
                spec.scalarType == .float16
            else { throw RunError.mismatch(id) }
        }
        self.d = d
        function = f
        if case .ndArray(let spec) = d.outputDescriptor(of: "logits") {
            guard name == "main", d.outputNames.count == 1, spec.scalarType == .float16,
                spec.shape == [1, -1, 202048] || spec.shape == [1, 1, 202048]
            else { throw RunError.mismatch("output") }
            output = spec
        } else {
            guard name == "prefill", d.outputNames.isEmpty else { throw RunError.mismatch("output") }
            output = nil
        }
    }

    func vector(_ name: String, _ ids: ArraySlice<Int32>) throws -> NDArray {
        guard case .ndArray(let spec) = d.inputDescriptor(of: name), spec.scalarType == .int32,
            spec.shape == [1, -1]
        else { throw RunError.mismatch(name) }
        var x = NDArray(descriptor: spec.resolvingDynamicDimensions([1, ids.count]))
        guard x.interleaveLayout == nil, x.strides.last == 1 else { throw RunError.mismatch("stride") }
        x.mutableView(as: Int32.self).withUnsafeMutablePointer { ptr, _, _ in
            for (i, id) in ids.enumerated() { ptr[i] = id }
        }
        return x
    }
}
