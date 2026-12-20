import CoreAI
import Foundation

struct ProbeState {
    private var key: NDArray
    private var value: NDArray
    private var convolution: NDArray
    private var recurrent: NDArray
    private var embedding: NDArray

    init(_ descriptor: InferenceFunctionDescriptor) throws {
        func blank(_ name: String) throws -> NDArray {
            guard case .ndArray(let spec) = descriptor.stateDescriptor(of: name) else {
                throw Problem.invalid("state descriptor")
            }
            let layout = spec.resolvingDynamicDimensions(spec.shape.map { $0 < 0 ? 4096 : $0 })
            var result = NDArray(descriptor: layout)
            result.mutableRawView().withUnsafeMutableBytes { bytes, _, _ in
                _ = bytes.initializeMemory(as: UInt8.self, repeating: 0, count: layout.minimumByteCount)
            }
            return result
        }
        guard
            Set(descriptor.stateNames) == [
                "keyCache0", "valueCache0", "convStates", "recurrentStates", "pleConvStates",
            ]
        else { throw Problem.invalid("Expected four layers") }
        key = try blank("keyCache0")
        value = try blank("valueCache0")
        convolution = try blank("convStates")
        recurrent = try blank("recurrentStates")
        embedding = try blank("pleConvStates")
    }

    mutating func evaluate(_ entry: GraphEntry, _ inputs: [String: NDArray]) async throws -> NDArray {
        var result = NDArray(descriptor: entry.output)
        var states = InferenceFunction.MutableViews()
        states.insert(&key, for: "keyCache0")
        states.insert(&value, for: "valueCache0")
        states.insert(&convolution, for: "convStates")
        states.insert(&recurrent, for: "recurrentStates")
        states.insert(&embedding, for: "pleConvStates")
        var outputs = InferenceFunction.MutableViews()
        outputs.insert(&result, for: entry.label)
        _ = try await entry.function.run(inputs: inputs, states: states, outputViews: outputs)
        try Task.checkCancellation()
        return result
    }
}
