import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct EngineStateCopyTests {
    struct Placement: Sendable, CustomTestStringConvertible {
        let rowPadding: Int
        let elementStride: Int
        let capacity: Int

        var testDescription: String {
            "row padding \(rowPadding), element stride \(elementStride), capacity \(capacity)"
        }
    }

    enum Interruption: Sendable, CustomTestStringConvertible {
        case drafterThrows, callThrows, cancelledInTheDrafter, cancelledAfterTheRead, cancelledInTheObserver

        var testDescription: String { String(describing: self) }
    }

    struct Outcome: Sendable {
        var observed: [Int32] = []
        var logits: [[Float16]] = []
        var notified: [Int32] = []
        var error: String?
    }

    struct RangePlacement: Sendable, CustomTestStringConvertible {
        let state: [Int]
        let strides: [Int]
        let start: [Int]
        let shape: [Int]
        var newStrides: [Int]?
        var width = 2
        let ranges: Int
        let length: Int

        var testDescription: String {
            "state \(state), strides \(strides), \(8 * width)-bit, from \(start) over \(shape)"
                + (newStrides.map { " into strides \($0)" } ?? "")
        }
    }

    static let copies = [
        DraftStateCopy(input: "window", state: "k", layer: nil, window: 3),
        DraftStateCopy(input: "all", state: "k", layer: 0, window: nil),
    ]

    static let rangePlacements = [
        RangePlacement(
            state: [2, 8, 3], strides: [24, 3, 1], start: [1, 2, 0], shape: [1, 5, 3], ranges: 1, length: 15),
        RangePlacement(
            state: [2, 8, 3], strides: [24, 3, 1], start: [0, 3, 0], shape: [1, 5, 3], width: 4, ranges: 1, length: 15),
        RangePlacement(
            state: [1, 1, 4, 16, 512], strides: [32768, 32768, 8192, 512, 1], start: [0, 0, 0, 5, 0],
            shape: [1, 1, 4, 8, 512], ranges: 4, length: 4096),
        RangePlacement(
            state: [5, 1, 16, 16, 256], strides: [65536, 65536, 4096, 256, 1], start: [4, 0, 0, 9, 0],
            shape: [1, 1, 16, 7, 256], ranges: 16, length: 1792),
        RangePlacement(
            state: [1, 1, 4, 8, 512], strides: [16384, 16384, 4096, 512, 1], start: [0, 0, 0, 0, 0],
            shape: [1, 1, 4, 8, 512], ranges: 1, length: 16384),
        RangePlacement(
            state: [2, 8, 3], strides: [40, 5, 1], start: [1, 2, 0], shape: [1, 5, 3], ranges: 5, length: 3),
        RangePlacement(
            state: [2, 8, 3], strides: [48, 6, 2], start: [1, 2, 0], shape: [1, 5, 3], ranges: 15, length: 1),
        RangePlacement(
            state: [2, 8, 3], strides: [56, 7, 2], start: [1, 2, 0], shape: [1, 6, 3], ranges: 18, length: 1),
        RangePlacement(
            state: [2, 8, 2, 3], strides: [64, 8, 3, 1], start: [1, 3, 0, 0], shape: [1, 5, 2, 3], ranges: 5, length: 6),
        RangePlacement(
            state: [2, 8, 3], strides: [24, 3, 1], start: [1, 2, 0], shape: [1, 5, 3],
            newStrides: [25, 5, 1], ranges: 5, length: 3),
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

    private static func top(_ values: [Float16]) -> Int32 {
        Int32(values.indices.reduce(0) { values[$1] > values[$0] ? $1 : $0 })
    }

    private static func reference(_ input: [Int32], count: Int) -> [Int32] {
        var history = input
        for _ in 0..<count { history.append(top(rows(history)[history.count - 1])) }
        return Array(history[input.count...])
    }

    private static func keys(_ history: [Int32], layer: Int, positions: Range<Int>) -> [Int] {
        positions.flatMap { position in (0..<3).map { 3 * Int(history[position]) + 5 * layer + $0 } }
    }

    private static func keyValueRange(_ history: [Int32]) -> [Int] {
        let tokens = history.map { Int($0) }
        let keys = (0..<2).flatMap { head in tokens.flatMap { token in (0..<3).map { 3 * token + 5 * head + $0 } } }
        return keys + tokens.flatMap { token in (0..<2).map { 7 * token + $0 } }
    }

    private static func offsets(_ shape: [Int], _ strides: [Int]) -> [Int] {
        shape.indices.reduce([0]) { partial, axis in
            partial.flatMap { base in (0..<shape[axis]).map { base + $0 * strides[axis] } }
        }
    }

    private static func values(_ array: NDArray) throws -> [Int] {
        let offsets = Self.offsets(array.shape, array.strides)
        let raw = array.rawView().withUnsafeBytes { pointer, _, _ in
            offsets.map { pointer.load(fromByteOffset: $0 * 2, as: Float16.self) }
        }
        return try raw.map { try #require(Int(exactly: $0)) }
    }

    private static func overwrite(_ array: inout NDArray, with value: Float16) {
        let offsets = Self.offsets(array.shape, array.strides)
        array.mutableRawView().withUnsafeMutableBytes { pointer, _, _ in
            for offset in offsets { pointer.storeBytes(of: value, toByteOffset: offset * 2, as: Float16.self) }
        }
    }

    private static func lastLogits(_ engine: Engine) throws -> [Float16] {
        try #require(engine.hasLogits)
        return engine.logits()
    }

    private static func expectCopies(_ engine: Engine, _ history: [Int32], _ ranges: [Range<Int>]) throws {
        for range in ranges {
            for (layer, index) in [(0, 0), (1, 1), (nil, 1)] as [(Int?, Int)] {
                let copy = try engine.stateCopy("k", layer: layer, positions: range)
                let label = Comment(rawValue: "layer \(String(describing: layer)), positions \(range)")
                #expect(copy.shape == [1, range.count, 3], label)
                #expect(copy.scalarType == .float16, label)
                #expect(try Self.values(copy) == Self.keys(history, layer: index, positions: range), label)
            }
        }
    }

    private static func engine(_ condition: EngineSpeculationTests.Condition) -> Engine {
        EngineFake().engine(
            contextLimit: condition.contextLimit, chunk: condition.chunk, rule: condition.rule, fixedState: false)
    }

    private static func sequential(_ condition: EngineSpeculationTests.Condition) async -> (
        tokens: [Int32], logits: [[Float16]]
    ) {
        let engine = Self.engine(condition)
        var tokens: [Int32] = []
        var logits: [[Float16]] = []
        _ = try? await engine.generate(
            condition.input, maxTokens: condition.maxTokens, stopTokens: condition.stopTokens
        ) {
            tokens.append($0)
            logits.append(engine.logits())
        }
        return (tokens, logits)
    }

    private static func speculative(
        _ condition: EngineSpeculationTests.Condition, copies: [DraftStateCopy],
        script: EngineSpeculationTests.DraftScript, onLogits: ((Int32, [Float16]) -> Void)?
    ) async -> EngineSpeculationTests.Run {
        let engine = Self.engine(condition)
        var notified: [Int32] = []
        var run = EngineSpeculationTests.Run()
        do {
            run.output =
                try await engine.generateSpeculatively(
                    condition.input, maxTokens: condition.maxTokens, stopTokens: condition.stopTokens,
                    hiddenOutput: "hidden", maxDrafts: condition.maxDrafts, copies: copies,
                    drafter: { script.draft($0) }, onToken: { notified.append($0) }, onLogits: onLogits
                ).tokens
        } catch {
            run.error = String(describing: error)
        }
        run.notified = notified
        run.history = engine.tokens
        run.logits = engine.hasLogits ? engine.logits().map(\.bitPattern) : nil
        return run
    }

    @Test(
        "A copy of the given layer, or of the last layer when none is given, over positions from the start, from the middle, of one position and of all kept tokens has the shape and the values that the tokens give without buffers, also after a capacity growth, after keeping part of a provisional read and after discarding one, positions past the kept tokens are refused, and this holds for contiguous, padded and spaced rows of the state",
        arguments: [
            Placement(rowPadding: 0, elementStride: 1, capacity: 4),
            Placement(rowPadding: 2, elementStride: 1, capacity: 64),
            Placement(rowPadding: 1, elementStride: 2, capacity: 64),
        ])
    func copiesFollowTheTokens(_ placement: Placement) async throws {
        let engine = EngineFake().engine(
            capacity: placement.capacity, fixedState: false,
            keyLayout: (placement.rowPadding, placement.elementStride))
        var history: [Int32] = [5, 9, 2]
        try await engine.prefill(history)
        try Self.expectCopies(engine, history, [0..<3, 1..<3, 2..<3])
        let more: [Int32] = [3, 1, 8, 0, 6, 2]
        try await engine.prefill(more)
        history += more
        #expect(engine.kvCapacity == max(placement.capacity, 16))
        try Self.expectCopies(engine, history, [0..<9, 3..<7, 8..<9, 0..<1])
        try await engine.readProvisionally([4, 4, 1, 3])
        try engine.keep(2)
        history += [4, 4]
        try Self.expectCopies(engine, history, [0..<11, 9..<11])
        #expect(throws: StateCopyError.positionsOutOfRange(9..<12, tokens: 11)) {
            try engine.stateCopy("k", layer: nil, positions: 9..<12)
        }
        try await engine.readProvisionally([6, 5])
        try engine.discard()
        try Self.expectCopies(engine, history, [0..<11, 10..<11])
        #expect(throws: StateCopyError.positionsOutOfRange(11..<13, tokens: 11)) {
            try engine.stateCopy("k", layer: 0, positions: 11..<13)
        }
    }

    @Test(
        "The ranges of a copy lie inside the storage of the state and of the new array and put every copied element once at its place: one range for each index of the dimensions outside the positions for contiguous layouts, those of the asset included, and one for the whole copy when it takes all positions, one per row with padding after the rows, one per element with a stride between the elements, one per position with padding after the positions only and one per row with padding after the rows of the new array",
        arguments: rangePlacements)
    func copyRangesPutEveryElementOnce(_ placement: RangePlacement) {
        let type: NDArray.ScalarType = placement.width == 2 ? .float16 : .float32
        let width = placement.width
        let state = NDArray(shape: placement.state, scalarType: type, strides: placement.strides)
        let copy =
            placement.newStrides.map { NDArray(shape: placement.shape, scalarType: type, strides: $0) }
            ?? NDArray(shape: placement.shape, scalarType: type)
        let ranges = Array(
            StateBuffer.copyRanges(
                shape: placement.shape, start: placement.start, strides: placement.strides, newStrides: copy.strides,
                width: width))
        let storage = state.rawView().bytes.byteCount
        let newStorage = copy.rawView().bytes.byteCount
        #expect(ranges.count == placement.ranges)
        for range in ranges {
            #expect(range.source.count == placement.length * width && range.target.count == placement.length * width)
            #expect(range.source.lowerBound >= 0 && range.source.upperBound <= storage)
            #expect(range.target.lowerBound >= 0 && range.target.upperBound <= newStorage)
        }
        #expect(ranges.reduce(0) { $0 + $1.target.count } == placement.shape.reduce(width, *))
        let base = zip(placement.start, placement.strides).reduce(0) { $0 + $1.0 * $1.1 }
        let sources = Self.offsets(placement.shape, placement.strides).map { ($0 + base) * width }
        let targets = Self.offsets(placement.shape, copy.strides).map { $0 * width }
        for (element, (source, target)) in zip(sources, targets).enumerated() {
            let shifts = ranges.filter { $0.target.lowerBound <= target && target + width <= $0.target.upperBound }
                .map { $0.source.lowerBound - $0.target.lowerBound }
            #expect(shifts == [source - target], Comment(rawValue: "element \(element)"))
        }
    }

    @Test(
        "Copies of layer 0 and 1 of contiguous rows of the state over positions from the start, from the middle and of the last one, after a capacity growth, are one range of all their positions each and hold the values that the tokens give"
    )
    func contiguousCopiesAreOneRange() async throws {
        let engine = EngineFake().engine(capacity: 4, fixedState: false)
        let history: [Int32] = [5, 9, 2, 3, 1, 8, 0, 6, 2]
        try await engine.prefill(Array(history[..<3]))
        try await engine.prefill(Array(history[3...]))
        #expect(engine.kvCapacity == 16)
        for layer in 0..<2 {
            for positions in [0..<9, 3..<7, 8..<9] {
                let copy = try engine.stateCopy("k", layer: layer, positions: positions)
                let ranges = StateBuffer.copyRanges(
                    shape: copy.shape, start: [layer, positions.lowerBound, 0], strides: [48, 3, 1],
                    newStrides: copy.strides, width: 2)
                let from = 2 * (48 * layer + 3 * positions.lowerBound)
                let expected = [[from..<from + 6 * positions.count, 0..<6 * positions.count]]
                let label = Comment(rawValue: "layer \(layer), positions \(positions)")
                #expect(ranges.map { [$0.source, $0.target] } == expected, label)
                #expect(try Self.values(copy) == Self.keys(history, layer: layer, positions: positions), label)
            }
        }
    }

    @Test(
        "A copy of a missing name, of a fixed state, of a state whose positions are its leading dimension, of a layer outside the state, of no positions or of positions outside the kept tokens, during a provisional read, after a failed call and after unload is refused and leaves the tokens, the logits and the states as they were"
    )
    func copiesAreRefused() async throws {
        let fake = EngineFake()
        let engine = fake.engine(fixedState: false)
        let history: [Int32] = [5, 9, 2, 3]
        try await engine.prefill(history)
        let logits = try Self.lastLogits(engine)
        #expect(throws: StateCopyError.missingState("x")) { try engine.stateCopy("x", layer: nil, positions: 0..<1) }
        #expect(throws: StateCopyError.noLayers("v")) { try engine.stateCopy("v", layer: nil, positions: 0..<1) }
        #expect(throws: StateCopyError.layerOutOfRange(layer: 2, layers: 2)) {
            try engine.stateCopy("k", layer: 2, positions: 0..<1)
        }
        #expect(throws: StateCopyError.layerOutOfRange(layer: -1, layers: 2)) {
            try engine.stateCopy("k", layer: -1, positions: 0..<1)
        }
        #expect(throws: StateCopyError.noPositions) { try engine.stateCopy("k", layer: nil, positions: 2..<2) }
        #expect(throws: StateCopyError.positionsOutOfRange(0..<5, tokens: 4)) {
            try engine.stateCopy("k", layer: nil, positions: 0..<5)
        }
        #expect(throws: StateCopyError.positionsOutOfRange(-1..<2, tokens: 4)) {
            try engine.stateCopy("k", layer: 0, positions: -1..<2)
        }
        #expect(engine.tokens == history)
        #expect(try Self.lastLogits(engine) == logits)
        try Self.expectCopies(engine, history, [0..<4])

        try await engine.readProvisionally([1, 6])
        #expect(throws: ProvisionalReadError.inProgress) { try engine.stateCopy("k", layer: nil, positions: 0..<1) }
        #expect(engine.tokens == history + [1, 6])
        #expect(try engine.provisionalLogits(row: 1) == Self.rows(history + [1, 6])[5])
        try engine.discard()
        try await engine.step(4)
        #expect(fake.keyValueRanges.last == Self.keyValueRange(history))
        #expect(try Self.lastLogits(engine) == Self.rows(history + [4])[4])

        fake.failure = (call: fake.calls.count, afterWriting: true)
        await #expect(throws: EngineFakeError.requested) { try await engine.readProvisionally([3]) }
        #expect(throws: ProvisionalReadError.needsReset) { try engine.stateCopy("k", layer: nil, positions: 0..<1) }
        #expect(engine.tokens == history + [4])
        #expect(!engine.hasLogits)
        await #expect(throws: ProvisionalReadError.needsReset) { try await engine.step(1) }
        engine.reset()
        engine.unload()
        #expect(throws: EngineError.unloaded) { try engine.stateCopy("k", layer: nil, positions: 0..<1) }
        #expect(engine.tokens.isEmpty)

        let hybrid = EngineFake().engine()
        try await hybrid.prefill([1, 2, 3])
        #expect(throws: StateCopyError.fixedState("s")) { try hybrid.stateCopy("s", layer: nil, positions: 0..<1) }
        #expect(hybrid.tokens == [1, 2, 3])
        try Self.expectCopies(hybrid, [1, 2, 3], [0..<3])
        try await hybrid.step(4)
        let reference = EngineFake().engine()
        try await reference.prefill([1, 2, 3])
        try await reference.step(4)
        #expect(try Self.lastLogits(hybrid) == Self.lastLogits(reference))
    }

    @Test(
        "Writing into a copy changes neither a later copy nor the logits that follow, and reading on after a reset, which rewrites the copied positions and grows the capacity, leaves the earlier copies as they were"
    )
    func copiesOwnTheirStorage() async throws {
        let fake = EngineFake()
        let engine = fake.engine(capacity: 4, fixedState: false)
        let history: [Int32] = [5, 9, 2]
        try await engine.prefill(history)
        var written = try engine.stateCopy("k", layer: nil, positions: 0..<3)
        let kept = try engine.stateCopy("k", layer: 0, positions: 0..<3)
        Self.overwrite(&written, with: 1999)
        #expect(try Self.values(written) == [Int](repeating: 1999, count: 9))
        try Self.expectCopies(engine, history, [0..<3])
        try await engine.step(4)
        #expect(fake.keyValueRanges.last == Self.keyValueRange(history))
        #expect(try Self.lastLogits(engine) == Self.rows(history + [4])[3])
        engine.reset()
        let other: [Int32] = [1, 8, 0, 6, 2, 7]
        try await engine.prefill(other)
        #expect(engine.kvCapacity == 8)
        #expect(try Self.values(kept) == Self.keys(history, layer: 0, positions: 0..<3))
        #expect(try Self.values(written) == [Int](repeating: 1999, count: 9))
        try Self.expectCopies(engine, other, [0..<6])
    }

    @Test(
        "In a fixed scenario with accepted, rejected and out-of-vocabulary drafts, every request holds under each input name the copy of the kept positions of its window from its layer, from position 0 while fewer tokens than the window are kept and only the last kept position for a window of 1, the record has the copy time, and a run of several rounds without copies records a copy time of exactly zero"
    )
    func requestsHoldTheKeptWindows() async throws {
        let engine = EngineFake().engine(fixedState: false)
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.reference(input, count: 30)
        let history = input + reference
        let wrong = (reference[6] + 1) % 7
        let scripts: [[Int32]] = [
            [reference[1], reference[2], reference[3]],
            [reference[5], wrong, reference[7]],
            [-1, reference[8], reference[9]],
            [reference[8], 7, reference[10]],
            [reference[10], reference[11], reference[12]],
        ]
        var requests: [DraftRequest] = []
        let result = try await engine.generateSpeculatively(
            input, maxTokens: 11, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
            copies: [
                DraftStateCopy(input: "window", state: "k", layer: nil, window: 7),
                DraftStateCopy(input: "all", state: "k", layer: 0, window: nil),
                DraftStateCopy(input: "last", state: "k", layer: 1, window: 1),
            ],
            drafter: { request in
                requests.append(request)
                return scripts[requests.count - 1]
            })
        #expect(requests.map(\.position) == [5, 9, 11, 12, 14])
        for request in requests {
            let end = request.position
            #expect(request.states.keys.sorted() == ["all", "last", "window"])
            let window = try #require(request.states["window"])
            let all = try #require(request.states["all"])
            let last = try #require(request.states["last"])
            #expect(window.shape == [1, min(end, 7), 3])
            #expect(try Self.values(window) == Self.keys(history, layer: 1, positions: max(0, end - 7)..<end))
            #expect(all.shape == [1, end, 3])
            #expect(try Self.values(all) == Self.keys(history, layer: 0, positions: 0..<end))
            #expect(last.shape == [1, 1, 3])
            #expect(try Self.values(last) == Self.keys(history, layer: 1, positions: (end - 1)..<end))
        }
        #expect(result.tokens == Array(reference.prefix(11)))
        #expect(engine.tokens == Array(history.prefix(15)))
        #expect(result.copyTime >= .zero)
        let plain = try await EngineFake().engine(fixedState: false).generateSpeculatively(
            input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3, drafter: { _ in [] })
        #expect(plain.rounds == 23)
        #expect(plain.copyTime == .zero)
    }

    @Test(
        "An entry that names a missing state or has a window below 1, which is refused before its state is looked up, throws its error in the first round, after the input is read and the first anchor is notified, without calling the drafter, and the engine keeps the logits of the input and reads on",
        arguments: [
            (DraftStateCopy(input: "k", state: "x", layer: nil, window: nil), StateCopyError.missingState("x")),
            (DraftStateCopy(input: "k", state: "k", layer: nil, window: 0), .noPositions),
            (DraftStateCopy(input: "k", state: "x", layer: nil, window: 0), .noPositions),
            (DraftStateCopy(input: "k", state: "k", layer: nil, window: -1), .noPositions),
            (DraftStateCopy(input: "k", state: "k", layer: 0, window: Int.min), .noPositions),
        ])
    func refusedEntriesThrowInTheFirstRound(_ copy: DraftStateCopy, _ expected: StateCopyError) async throws {
        let fake = EngineFake()
        let engine = fake.engine(fixedState: false)
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.reference(input, count: 1)
        var requests = 0
        var notified: [Int32] = []
        var thrown: (any Error)?
        do {
            _ = try await engine.generateSpeculatively(
                input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3, copies: [copy],
                drafter: { _ in
                    requests += 1
                    return []
                },
                onToken: { notified.append($0) })
        } catch {
            thrown = error
        }
        #expect(thrown as? StateCopyError == expected)
        #expect(requests == 0)
        #expect(notified == reference)
        #expect(engine.tokens == input)
        #expect(fake.calls.count == 2)
        #expect(try Self.lastLogits(engine) == Self.rows(input)[4])
        try await engine.step(reference[0])
        #expect(try Self.lastLogits(engine) == Self.rows(input + reference)[5])
    }

    @Test(
        "For every drafter and condition, the loop observes every output token once in order with the logits that the sequential generation and the tokens give at its position, the requests hold the copies of the kept tokens, and the output, the notifications, the final tokens, the logits and the error equal those of the loop without copies or observation",
        arguments: EngineSpeculationTests.drafters, EngineSpeculationTests.conditions)
    func observationMatchesTheSequentialGeneration(
        drafter: EngineSpeculationTests.Drafter, condition: EngineSpeculationTests.Condition
    ) async throws {
        let sequential = await Self.sequential(condition)
        let inputCount = condition.input.count
        let script = EngineSpeculationTests.DraftScript(drafter, reference: sequential.tokens, inputCount: inputCount)
        let plainScript = EngineSpeculationTests.DraftScript(
            drafter, reference: sequential.tokens, inputCount: inputCount)
        var observed: [Int32] = []
        var logits: [[Float16]] = []
        let observing = await Self.speculative(condition, copies: Self.copies, script: script) {
            observed.append($0)
            logits.append($1)
        }
        let plain = await Self.speculative(condition, copies: [], script: plainScript, onLogits: nil)
        #expect(observing == plain)
        #expect(observed == observing.notified)
        #expect(observed == sequential.tokens)
        #expect(logits.map { $0.map(\.bitPattern) } == sequential.logits.map { $0.map(\.bitPattern) })
        let rows = Self.rows(condition.input + observed)
        #expect(logits == observed.indices.map { rows[inputCount - 1 + $0] })
        let history = condition.input + sequential.tokens
        #expect(plainScript.requests.allSatisfy { $0.states.isEmpty })
        for request in script.requests {
            let end = request.position
            let window = try #require(request.states["window"])
            let all = try #require(request.states["all"])
            #expect(window.shape == [1, min(end, 3), 3])
            #expect(try Self.values(window) == Self.keys(history, layer: 1, positions: max(0, end - 3)..<end))
            #expect(all.shape == [1, end, 3])
            #expect(try Self.values(all) == Self.keys(history, layer: 0, positions: 0..<end))
        }
    }

    @Test(
        "When the drafter throws, a verification call throws, or the task is cancelled in the drafter, after a verification read or in the observer, the observed tokens are the notified ones and the observed logits are those that the tokens give at their positions",
        arguments: [
            Interruption.drafterThrows, .callThrows, .cancelledInTheDrafter, .cancelledAfterTheRead,
            .cancelledInTheObserver,
        ])
    func interruptedRunsObserveTheNotifiedTokens(_ interruption: Interruption) async throws {
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.reference(input, count: 30)
        let outcome = await Task { () async -> Outcome in
            let fake = EngineFake()
            fake.failure = interruption == .callThrows ? (call: 3, afterWriting: true) : nil
            fake.cancelsAt = interruption == .cancelledAfterTheRead ? 3 : nil
            let engine = fake.engine(fixedState: false)
            let script = EngineSpeculationTests.DraftScript(.correct, reference: reference, inputCount: input.count)
            var outcome = Outcome()
            do {
                _ = try await engine.generateSpeculatively(
                    input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3, copies: Self.copies,
                    drafter: { request in
                        if script.requests.count == 1, interruption == .drafterThrows {
                            throw EngineSpeculationTests.DraftFailure()
                        }
                        if script.requests.count == 1, interruption == .cancelledInTheDrafter {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                        return script.draft(request)
                    },
                    onToken: { outcome.notified.append($0) },
                    onLogits: { token, logits in
                        if outcome.observed.count == 1, interruption == .cancelledInTheObserver {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                        outcome.observed.append(token)
                        outcome.logits.append(logits)
                    })
            } catch {
                outcome.error = String(describing: error)
            }
            return outcome
        }.value
        let expected: any Error =
            switch interruption {
            case .drafterThrows: EngineSpeculationTests.DraftFailure()
            case .callThrows: EngineFakeError.requested
            default: CancellationError()
            }
        let rows = Self.rows(input + reference)
        #expect(outcome.error == String(describing: expected))
        #expect(outcome.notified == Array(reference.prefix(5)))
        #expect(outcome.observed == outcome.notified)
        #expect(outcome.logits == (0..<5).map { rows[input.count - 1 + $0] })
    }
}
