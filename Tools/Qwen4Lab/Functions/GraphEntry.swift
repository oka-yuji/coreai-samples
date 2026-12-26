import CoreAI
import Foundation

struct GraphEntry {
    let descriptor: InferenceFunctionDescriptor
    let output: NDArrayDescriptor
    let label: String
    let function: InferenceFunction

    init(_ model: AIModel, _ name: String, matching reference: InferenceFunctionDescriptor? = nil, positions: Int = 1)
        throws
    {
        guard let info = model.functionDescriptor(for: name) else {
            throw Problem.invalid("Missing model descriptor")
        }
        let supported =
            name == "verify"
            ? (reference != nil && (2...3).contains(positions))
            : (positions == 1 && ["main", "mainroutes", "decode"].contains(name))
        guard supported,
            Set(info.inputNames) == ["input_ids", "position_ids", "ple_rows"], info.outputNames.count == 1,
            let label = info.outputNames.first, case .ndArray(let spec) = info.outputDescriptor(of: label),
            spec.scalarType == .float16, spec.shape.count == 3,
            spec.shape[0] == 1, [positions, -1].contains(spec.shape[1]),
            spec.shape[2] == (name == "mainroutes" ? 248352 : 248320)
        else { throw Problem.invalid("Unknown or incompatible entry") }
        func matches(_ lhs: InferenceValue.Descriptor?, _ rhs: InferenceValue.Descriptor?) -> Bool {
            guard case .ndArray(let a) = lhs, case .ndArray(let b) = rhs else { return false }
            return a == b
        }
        if let reference {
            guard Set(info.stateNames) == Set(reference.stateNames),
                info.stateNames.allSatisfy({ matches(info.stateDescriptor(of: $0), reference.stateDescriptor(of: $0)) }
                ),
                info.inputNames.allSatisfy({ matches(info.inputDescriptor(of: $0), reference.inputDescriptor(of: $0)) })
            else { throw Problem.invalid("Incompatible state or inputs") }
        }
        guard let function = try model.loadFunction(named: name) else { throw Problem.invalid("Missing function") }
        self.function = function
        descriptor = info
        output = spec.resolvingDynamicDimensions([1, positions, spec.shape[2]])
        self.label = label
    }

    func vector(_ name: String, _ ids: ArraySlice<Int32>) throws -> NDArray {
        guard case .ndArray(let spec) = descriptor.inputDescriptor(of: name),
            spec.shape == [1, -1], spec.scalarType == .int32, !ids.isEmpty
        else { throw Problem.invalid("Expected dynamic IDs") }
        var result = NDArray(descriptor: spec.resolvingDynamicDimensions([1, ids.count]))
        guard result.interleaveLayout == nil, result.strides.last == 1 else { throw Problem.invalid("ID stride") }
        result.mutableView(as: Int32.self).withUnsafeMutablePointer { pointer, _, _ in
            for (index, token) in ids.enumerated() { pointer[index] = token }
        }
        return result
    }
}
