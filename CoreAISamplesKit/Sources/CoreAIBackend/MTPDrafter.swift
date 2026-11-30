import CoreAI
import Foundation

struct MTPDrafter {
    typealias Tensor = (name: String, scalarType: NDArray.ScalarType?, shape: [Int])

    enum Failure: Error, Equatable {
        case missingFunction(String)
        case states([String])
        case inputNames([String])
        case inputType(String)
        case inputShape(String)
        case outputs([String])
        case outputType
        case outputShape([Int])
        case count(Int)
        case position(Int)
        case hiddenStates(Int)
        case missingState(String)
        case stateType(String)
        case stateShape(String, [Int])
        case stateStrides(String, expected: [Int], found: [Int])
        case draftTokens
    }

    static let hiddenSize = 5_376
    static let window = 1_025
    static let hiddenOutput = "hidden_states"
    static let tokensOutput = "draft_tokens"
    static let keyValues: [(input: String, state: String, heads: Int, width: Int, window: Int?)] = [
        ("k_sliding", "slidingKeyCache", 16, 256, window), ("v_sliding", "slidingValueCache", 16, 256, window),
        ("k_full", "keyCache", 4, 512, nil), ("v_full", "valueCache", 4, 512, nil),
    ]
    static let copies = keyValues.map {
        DraftStateCopy(input: $0.input, state: $0.state, layer: nil, window: $0.window)
    }
    static let fixedInputs: [Tensor] =
        [
            ("input_ids", .int32, [1, 1]), ("hidden_states", .float16, [1, 1, hiddenSize]),
            ("position_ids", .int32, [1, 1]),
        ]
        + keyValues.map { ($0.input, .float16, [1, 1, $0.heads, -1, $0.width]) }

    let draftCount: Int
    let preferredStrides: (String, [Int]) -> [Int]
    let call: ([String: NDArray]) async throws -> NDArray?

    static func draftCount(inputs: [Tensor], outputs: [Tensor], states: [String]) throws(Failure) -> Int {
        guard states.isEmpty else { throw .states(states) }
        guard inputs.map({ $0.name }).sorted() == fixedInputs.map({ $0.name }).sorted() else {
            throw .inputNames(inputs.map { $0.name })
        }
        for tensor in fixedInputs {
            guard let found = inputs.first(where: { $0.name == tensor.name }), found.scalarType == tensor.scalarType
            else { throw .inputType(tensor.name) }
            guard found.shape == tensor.shape else { throw .inputShape(tensor.name) }
        }
        guard outputs.count == 1, let output = outputs.first, output.name == tokensOutput else {
            throw .outputs(outputs.map { $0.name })
        }
        guard output.scalarType == .int32 else { throw .outputType }
        guard output.shape.count == 2, output.shape[0] == 1, output.shape[1] >= 1 else {
            throw .outputShape(output.shape)
        }
        return output.shape[1]
    }

    static func load(contentsOf url: URL, function name: String) async throws -> (
        drafter: Self, stats: Engine.LoadStats
    ) {
        let clock = ContinuousClock()
        let start = clock.now
        let options = Engine.specializationOptions()
        let resolved = try await Engine.resolveModel(
            query: { try AIModelCache.default.model(for: url, options: options) },
            fallback: { try await AIModel.specialize(contentsOf: url, options: options) })
        guard let descriptor = resolved.model.functionDescriptor(for: name),
            let function = try resolved.model.loadFunction(named: name)
        else { throw Failure.missingFunction(name) }
        func tensors(_ names: [String], _ describe: (String) -> InferenceValue.Descriptor?) -> [Tensor] {
            names.map { item in
                guard case .ndArray(let array) = describe(item), array.interleaveLayout == nil else {
                    return (item, nil, [])
                }
                return (item, array.scalarType, array.shape.map { max($0, -1) })
            }
        }
        let count = try draftCount(
            inputs: tensors(descriptor.inputNames, descriptor.inputDescriptor(of:)),
            outputs: tensors(descriptor.outputNames, descriptor.outputDescriptor(of:)), states: descriptor.stateNames)
        let drafter = Self(
            draftCount: count,
            preferredStrides: { input, shape in
                guard case .ndArray(let array) = descriptor.inputDescriptor(of: input) else { return [] }
                return array.resolvingDynamicDimensions(shape).preferredStrides
            },
            call: { inputs in
                var outputs = try await function.run(inputs: inputs)
                return outputs.remove(tokensOutput)?.ndArray
            })
        let stats = Engine.LoadStats(
            cached: resolved.cached, specializeSeconds: resolved.specializeSeconds,
            totalSeconds: (clock.now - start) / .seconds(1),
            requestedComputeUnit: Engine.computeUnitName(options.preferredComputeUnitKind),
            expectsFrequentReshapes: options.expectFrequentReshapes, cacheQueryError: resolved.cacheQueryError)
        return (drafter, stats)
    }

    func inputs(for request: DraftRequest) throws(Failure) -> [String: NDArray] {
        guard request.count >= 1, request.count <= draftCount else { throw .count(request.count) }
        guard request.position >= 1, let position = Int32(exactly: request.position) else {
            throw .position(request.position)
        }
        guard request.hiddenStates.count == Self.hiddenSize else { throw .hiddenStates(request.hiddenStates.count) }
        var inputs: [String: NDArray] = [:]
        for entry in Self.keyValues {
            guard let array = request.states[entry.input] else { throw .missingState(entry.input) }
            guard array.scalarType == .float16 else { throw .stateType(entry.input) }
            let length = entry.window.map { min(request.position, $0) } ?? request.position
            let shape = [1, 1, entry.heads, length, entry.width]
            guard array.shape == shape else { throw .stateShape(entry.input, array.shape) }
            let strides = preferredStrides(entry.input, shape)
            guard array.strides == strides else {
                throw .stateStrides(entry.input, expected: strides, found: array.strides)
            }
            inputs[entry.input] = array
        }
        var hidden = NDArray(shape: [1, 1, Self.hiddenSize], scalarType: .float16)
        hidden.mutableView(as: Float16.self).withUnsafeMutablePointer { pointer, _, _ in
            for (index, value) in request.hiddenStates.enumerated() { pointer[index] = value }
        }
        inputs["hidden_states"] = hidden
        inputs["input_ids"] = Self.scalar(request.anchor)
        inputs["position_ids"] = Self.scalar(position)
        return inputs
    }

    func draft(_ request: DraftRequest) async throws -> [Int32] {
        let arrays = try inputs(for: request)
        guard let tokens = try await call(arrays), tokens.scalarType == .int32, tokens.shape == [1, draftCount] else {
            throw Failure.draftTokens
        }
        return tokens.view(as: Int32.self).withUnsafePointer { pointer, _, strides in
            let step = strides[1]
            return (0..<request.count).map { pointer[$0 * step] }
        }
    }

    private static func scalar(_ value: Int32) -> NDArray {
        var array = NDArray(shape: [1, 1], scalarType: .int32)
        array.mutableView(as: Int32.self).withUnsafeMutablePointer { pointer, _, _ in pointer[0] = value }
        return array
    }
}
