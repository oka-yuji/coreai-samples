import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct MTPDrafterTests {
    enum DescriptorChange: CaseIterable, Sendable, CustomTestStringConvertible {
        case missingInput, extraInput, renamedInput, inputType, notAnArray, inputRank, hiddenSize, headCount
        case headDimension, fixedPositions, outputName, extraOutput, noOutput, outputType, outputRank, outputBatch
        case dynamicDrafts, noDrafts, state

        var testDescription: String { String(describing: self) }
    }

    enum RequestChange: CaseIterable, Sendable, CustomTestStringConvertible {
        case missingKey, missingValue, keyType, slidingAsLongAsThePosition, slidingAsLongAsTheWindow
        case fullOneShorter, fullOneLonger, slidingHeads, fullWidth, fullRank, paddedStrides, shortHidden, longHidden
        case noDrafts, tooManyDrafts, noPosition, positionBeyondInt32

        var testDescription: String { String(describing: self) }
    }

    static let names = ["hidden_states", "input_ids", "k_full", "k_sliding", "position_ids", "v_full", "v_sliding"]

    static let inputs: [MTPDrafter.Tensor] = [
        ("input_ids", .int32, [1, 1]), ("hidden_states", .float16, [1, 1, 5_376]), ("position_ids", .int32, [1, 1]),
        ("k_sliding", .float16, [1, 1, 16, -1, 256]), ("v_sliding", .float16, [1, 1, 16, -1, 256]),
        ("k_full", .float16, [1, 1, 4, -1, 512]), ("v_full", .float16, [1, 1, 4, -1, 512]),
    ]

    static func rowMajor(_ name: String, _ shape: [Int]) -> [Int] {
        shape.indices.map { shape[($0 + 1)...].reduce(1, *) }
    }

    static func drafter(
        call: @escaping ([String: NDArray]) async throws -> NDArray? = { _ in
            Issue.record("The function ran for a refused request")
            return nil
        }
    ) -> MTPDrafter {
        MTPDrafter(draftCount: 7, preferredStrides: rowMajor, call: call)
    }

    static func keyValues(position: Int, sliding: Int? = nil, full: Int? = nil) -> [String: NDArray] {
        let slidingShape = [1, 1, 16, sliding ?? min(position, 1_025), 256]
        let fullShape = [1, 1, 4, full ?? position, 512]
        return [
            "k_sliding": NDArray(shape: slidingShape, scalarType: .float16),
            "v_sliding": NDArray(shape: slidingShape, scalarType: .float16),
            "k_full": NDArray(shape: fullShape, scalarType: .float16),
            "v_full": NDArray(shape: fullShape, scalarType: .float16),
        ]
    }

    static func hiddenValues(_ count: Int = 5_376) -> [Float16] {
        (0..<count).map { Float16(Float($0 % 1_031) / 8 - 64) }
    }

    static func request(
        position: Int, count: Int = 3, hidden: [Float16] = hiddenValues(), states: [String: NDArray]? = nil
    ) -> DraftRequest {
        DraftRequest(
            anchor: 4_321, position: position, hiddenStates: hidden, count: count,
            states: states ?? keyValues(position: position))
    }

    static func tokens(_ values: [Int32], shape: [Int]) -> NDArray {
        var array = NDArray(shape: shape, scalarType: .int32)
        array.mutableView(as: Int32.self).withUnsafeMutablePointer { pointer, _, _ in
            for (index, value) in values.enumerated() { pointer[index] = value }
        }
        return array
    }

    static func ints(_ array: NDArray) -> [Int32] {
        let count = array.shape.reduce(1, *)
        return array.view(as: Int32.self).withUnsafePointer { pointer, _, _ in (0..<count).map { pointer[$0] } }
    }

    static func halves(_ array: NDArray) -> [UInt16] {
        let count = array.shape.reduce(1, *)
        return array.view(as: Float16.self).withUnsafePointer { pointer, _, _ in
            (0..<count).map { pointer[$0].bitPattern }
        }
    }

    static func address(_ array: NDArray) -> Int {
        array.rawView().withUnsafeBytes { pointer, _, _ in Int(bitPattern: pointer) }
    }

    static func descriptor(_ change: DescriptorChange) -> (
        inputs: [MTPDrafter.Tensor], outputs: [MTPDrafter.Tensor], states: [String], expected: MTPDrafter.Failure
    ) {
        var inputs = Self.inputs
        var outputs: [MTPDrafter.Tensor] = [("draft_tokens", .int32, [1, 7])]
        var states: [String] = []
        func replace(_ tensor: MTPDrafter.Tensor) { inputs = inputs.map { $0.name == tensor.name ? tensor : $0 } }
        let expected: MTPDrafter.Failure
        switch change {
        case .missingInput:
            inputs.removeAll { $0.name == "position_ids" }
            expected = .inputNames(inputs.map { $0.name })
        case .extraInput:
            inputs.append(("attention_mask", .int32, [1, -1]))
            expected = .inputNames(inputs.map { $0.name })
        case .renamedInput:
            inputs = inputs.map {
                $0.name == "k_full" ? (name: "key_full", scalarType: $0.scalarType, shape: $0.shape) : $0
            }
            expected = .inputNames(inputs.map { $0.name })
        case .inputType:
            replace(("hidden_states", .float32, [1, 1, 5_376]))
            expected = .inputType("hidden_states")
        case .notAnArray:
            replace(("k_sliding", nil, []))
            expected = .inputType("k_sliding")
        case .inputRank:
            replace(("hidden_states", .float16, [1, 5_376]))
            expected = .inputShape("hidden_states")
        case .hiddenSize:
            replace(("hidden_states", .float16, [1, 1, 4_096]))
            expected = .inputShape("hidden_states")
        case .headCount:
            replace(("v_sliding", .float16, [1, 1, 8, -1, 256]))
            expected = .inputShape("v_sliding")
        case .headDimension:
            replace(("k_full", .float16, [1, 1, 4, -1, 256]))
            expected = .inputShape("k_full")
        case .fixedPositions:
            replace(("v_full", .float16, [1, 1, 4, 16_896, 512]))
            expected = .inputShape("v_full")
        case .outputName:
            outputs = [("tokens", .int32, [1, 7])]
            expected = .outputs(["tokens"])
        case .extraOutput:
            outputs.append(("logits", .float16, [1, 1, 262_144]))
            expected = .outputs(["draft_tokens", "logits"])
        case .noOutput:
            outputs = []
            expected = .outputs([])
        case .outputType:
            outputs = [("draft_tokens", .float16, [1, 7])]
            expected = .outputType
        case .outputRank:
            outputs = [("draft_tokens", .int32, [7])]
            expected = .outputShape([7])
        case .outputBatch:
            outputs = [("draft_tokens", .int32, [2, 7])]
            expected = .outputShape([2, 7])
        case .dynamicDrafts:
            outputs = [("draft_tokens", .int32, [1, -1])]
            expected = .outputShape([1, -1])
        case .noDrafts:
            outputs = [("draft_tokens", .int32, [1, 0])]
            expected = .outputShape([1, 0])
        case .state:
            states = ["cache"]
            expected = .states(["cache"])
        }
        return (inputs, outputs, states, expected)
    }

    static func refusal(_ change: RequestChange) -> (request: DraftRequest, expected: MTPDrafter.Failure) {
        func changed(_ position: Int, _ name: String, _ array: NDArray) -> DraftRequest {
            var states = keyValues(position: position)
            states[name] = array
            return request(position: position, states: states)
        }
        let padded = [4 * 1_100 * 520, 4 * 1_100 * 520, 1_100 * 520, 520, 1]
        switch change {
        case .missingKey:
            var states = keyValues(position: 1_100)
            states["k_sliding"] = nil
            return (request(position: 1_100, states: states), .missingState("k_sliding"))
        case .missingValue:
            var states = keyValues(position: 1_100)
            states["v_full"] = nil
            return (request(position: 1_100, states: states), .missingState("v_full"))
        case .keyType:
            let array = NDArray(shape: [1, 1, 16, 1_025, 256], scalarType: .float32)
            return (changed(1_100, "k_sliding", array), .stateType("k_sliding"))
        case .slidingAsLongAsThePosition:
            let array = NDArray(shape: [1, 1, 16, 1_100, 256], scalarType: .float16)
            return (changed(1_100, "k_sliding", array), .stateShape("k_sliding", [1, 1, 16, 1_100, 256]))
        case .slidingAsLongAsTheWindow:
            let array = NDArray(shape: [1, 1, 16, 1_025, 256], scalarType: .float16)
            return (changed(5, "v_sliding", array), .stateShape("v_sliding", [1, 1, 16, 1_025, 256]))
        case .fullOneShorter:
            let array = NDArray(shape: [1, 1, 4, 1_099, 512], scalarType: .float16)
            return (changed(1_100, "k_full", array), .stateShape("k_full", [1, 1, 4, 1_099, 512]))
        case .fullOneLonger:
            let array = NDArray(shape: [1, 1, 4, 1_101, 512], scalarType: .float16)
            return (changed(1_100, "v_full", array), .stateShape("v_full", [1, 1, 4, 1_101, 512]))
        case .slidingHeads:
            let array = NDArray(shape: [1, 1, 8, 1_025, 256], scalarType: .float16)
            return (changed(1_100, "k_sliding", array), .stateShape("k_sliding", [1, 1, 8, 1_025, 256]))
        case .fullWidth:
            let array = NDArray(shape: [1, 1, 4, 1_100, 256], scalarType: .float16)
            return (changed(1_100, "v_full", array), .stateShape("v_full", [1, 1, 4, 1_100, 256]))
        case .fullRank:
            let array = NDArray(shape: [1, 4, 1_100, 512], scalarType: .float16)
            return (changed(1_100, "k_full", array), .stateShape("k_full", [1, 4, 1_100, 512]))
        case .paddedStrides:
            let array = NDArray(shape: [1, 1, 4, 1_100, 512], scalarType: .float16, strides: padded)
            let expected = rowMajor("k_full", [1, 1, 4, 1_100, 512])
            return (changed(1_100, "k_full", array), .stateStrides("k_full", expected: expected, found: padded))
        case .shortHidden:
            return (request(position: 1_100, hidden: hiddenValues(5_375)), .hiddenStates(5_375))
        case .longHidden:
            return (request(position: 1_100, hidden: hiddenValues(5_377)), .hiddenStates(5_377))
        case .noDrafts:
            return (request(position: 1_100, count: 0), .count(0))
        case .tooManyDrafts:
            return (request(position: 1_100, count: 8), .count(8))
        case .noPosition:
            return (request(position: 0, states: keyValues(position: 1)), .position(0))
        case .positionBeyondInt32:
            let position = Int(Int32.max) + 1
            return (request(position: position, states: keyValues(position: 1)), .position(position))
        }
    }

    @Test("A descriptor that matches the fixed definition passes and gives the number of drafts from its output shape")
    func fixedDefinitionPasses() throws {
        let seven = try MTPDrafter.draftCount(
            inputs: Self.inputs, outputs: [("draft_tokens", .int32, [1, 7])], states: [])
        let three = try MTPDrafter.draftCount(
            inputs: Array(Self.inputs.reversed()), outputs: [("draft_tokens", .int32, [1, 3])], states: [])
        #expect(seven == 7)
        #expect(three == 3)
    }

    @Test(
        "A descriptor that differs from the fixed definition in one input, output or state is refused",
        arguments: DescriptorChange.allCases)
    func otherDescriptorsAreRefused(change: DescriptorChange) {
        let descriptor = Self.descriptor(change)
        #expect(throws: descriptor.expected) {
            try MTPDrafter.draftCount(
                inputs: descriptor.inputs, outputs: descriptor.outputs, states: descriptor.states)
        }
    }

    @Test(
        "The copies take the last layer of each attention kind, the last 1,025 positions of the sliding layers and all positions of the full layers"
    )
    func copiesFollowTheDrafterInputs() {
        let copies = MTPDrafter.copies
        #expect(copies.map(\.input) == ["k_sliding", "v_sliding", "k_full", "v_full"])
        #expect(copies.map(\.state) == ["slidingKeyCache", "slidingValueCache", "keyCache", "valueCache"])
        #expect(copies.map(\.layer) == [nil, nil, nil, nil])
        #expect(copies.map(\.window) == [1_025, 1_025, nil, nil])
        #expect(MTPDrafter.hiddenOutput == "hidden_states")
    }

    @Test(
        "The inputs hold the anchor, the position and the hidden states in their fixed shapes and pass the key and value arrays of the request without a copy",
        arguments: [1, 2, 1_024, 1_025, 1_026, 1_100])
    func inputsFollowTheRequest(position: Int) throws {
        let request = Self.request(position: position)
        let inputs = try Self.drafter().inputs(for: request)
        #expect(inputs.keys.sorted() == Self.names)
        let ids = try #require(inputs["input_ids"])
        #expect(ids.scalarType == .int32)
        #expect(ids.shape == [1, 1])
        #expect(Self.ints(ids) == [4_321])
        let positions = try #require(inputs["position_ids"])
        #expect(positions.scalarType == .int32)
        #expect(positions.shape == [1, 1])
        #expect(Self.ints(positions) == [Int32(position)])
        let hidden = try #require(inputs["hidden_states"])
        #expect(hidden.scalarType == .float16)
        #expect(hidden.shape == [1, 1, 5_376])
        #expect(Self.halves(hidden) == request.hiddenStates.map(\.bitPattern))
        for name in ["k_sliding", "v_sliding", "k_full", "v_full"] {
            let given = try #require(request.states[name])
            let passed = try #require(inputs[name])
            #expect(Self.address(passed) == Self.address(given), "\(name) is not the array of the request")
            #expect(passed.shape == given.shape)
        }
        #expect(inputs["v_sliding"]?.shape == [1, 1, 16, min(position, 1_025), 256])
        #expect(inputs["v_full"]?.shape == [1, 1, 4, position, 512])
    }

    @Test(
        "A request whose keys, values, hidden states, position or draft count differ from the contract is refused before the function runs",
        arguments: RequestChange.allCases)
    func requestsAreRefusedBeforeTheCall(change: RequestChange) async {
        let refusal = Self.refusal(change)
        #expect(throws: refusal.expected) { try Self.drafter().inputs(for: refusal.request) }
        await #expect(throws: refusal.expected) { try await Self.drafter().draft(refusal.request) }
    }

    @Test(
        "The drafter passes the seven inputs to the function and returns the first requested tokens", arguments: 1...7)
    func draftsAreTheFirstTokens(count: Int) async throws {
        let drafter = MTPDrafter(draftCount: 7, preferredStrides: Self.rowMajor) { inputs in
            #expect(inputs.keys.sorted() == Self.names)
            return Self.tokens([11, 12, 13, 14, 15, 16, 17], shape: [1, 7])
        }
        let drafts = try await drafter.draft(Self.request(position: 9, count: count))
        #expect(drafts == Array([11, 12, 13, 14, 15, 16, 17].prefix(count)))
    }

    @Test("A function output that is missing or is not int32 tokens of the shape [1, k] is refused")
    func malformedOutputsAreRefused() async {
        let outputs: [NDArray?] = [
            nil, NDArray(shape: [1, 7], scalarType: .float16), Self.tokens([1, 2, 3, 4, 5, 6], shape: [1, 6]),
            Self.tokens([1, 2, 3, 4, 5, 6, 7], shape: [7]),
        ]
        for output in outputs {
            let drafter = Self.drafter { _ in output }
            await #expect(throws: MTPDrafter.Failure.draftTokens) {
                try await drafter.draft(Self.request(position: 9))
            }
        }
    }
}
