import Accelerate
import CoreAI
import Foundation

public enum EngineError: Error, Equatable, LocalizedError {
    case missingFunction(String)
    case missingInput(String)
    case missingOutput
    case unsupportedState(String)
    case contextOverflow(needed: Int, limit: Int)
    case checkpointMismatch
    case unloaded
    case cacheQueryFailed(query: String, specialize: String)

    public var errorDescription: String? {
        guard case .cacheQueryFailed(let query, let specialize) = self else { return nil }
        return "The specialization cache query failed: \(query). Specializing again also failed: \(specialize)."
    }
}

enum StateCopyError: Error, Equatable {
    case missingState(String)
    case fixedState(String)
    case noLayers(String)
    case layerOutOfRange(layer: Int, layers: Int)
    case noPositions
    case positionsOutOfRange(Range<Int>, tokens: Int)
}

public final class Engine {
    public struct LoadStats: Sendable {
        public let cached: Bool
        public let specializeSeconds: Double
        public let totalSeconds: Double
        public let requestedComputeUnit: String?
        public let expectsFrequentReshapes: Bool?
        public let cacheQueryError: String?
        public internal(set) var recoveredPreparedCopy = false
    }

    public struct Stats: Sendable {
        public var prefillTokens = 0
        public var prefillSeconds = 0.0
        public var decodeTokens = 0
        public var decodeSeconds = 0.0
        public var prepareSeconds = 0.0

        public init() {}
    }

    public struct Checkpoint: Sendable {
        public let tokens: [Int32]
        let fixedStates: [Data]
        var logits: [Float16] = []

        public var stateBytes: Int { fixedStates.reduce(0) { $0 + $1.count } }
    }

    static let chunk256Assets: [(modelID: String, mainHash: String)] = [
        ("Qwen/Qwen3.5-0.8B", "41b46bd34a69c7a25e017122323e72c338ff1fb1a78f17888e5e04bb0c77a2ba"),
        ("Qwen/Qwen3.5-9B", "410d97a4b3c16ac7b52d30de13ff43234957e080a27db08af67c9052241ee01e"),
    ]

    static func prefillChunkSize(
        modelID: String?, assetHash: String?, isHybrid: Bool, physicalMemory: UInt64,
        adopted: [(modelID: String, mainHash: String)] = chunk256Assets
    ) -> Int {
        if isHybrid, adopted.contains(where: { $0.modelID == modelID && $0.mainHash == assetHash }) { return 256 }
        return physicalMemory >= 64 << 30 ? 4096 : 2048
    }

    typealias CallShapeRule = (avoidedEnds: ClosedRange<Int>, shortestAffectedLength: Int)

    static let callShapeRules: [String: CallShapeRule] = [
        "google/gemma-4-31B-it": (avoidedEnds: 97...112, shortestAffectedLength: 8)
    ]

    static func callShapeRule(modelID: String?, rules: [String: CallShapeRule] = callShapeRules) -> CallShapeRule? {
        modelID.flatMap { rules[$0] }
    }

    static func callLength(position: Int, remaining: Int, limit: Int, rule: CallShapeRule?) -> Int {
        var length = min(limit, remaining)
        guard let rule else { return length }
        while length >= rule.shortestAffectedLength, rule.avoidedEnds.contains(position + length) { length -= 1 }
        return length
    }

    static func callLengths(from position: Int, count: Int, limit: Int, rule: CallShapeRule?) -> [Int] {
        var lengths: [Int] = []
        var end = position
        while end < position + count {
            let length = callLength(position: end, remaining: position + count - end, limit: limit, rule: rule)
            lengths.append(length)
            end += length
        }
        return lengths
    }

    public let vocabSize: Int
    public let contextLimit: Int
    public let hasPrefillFunction: Bool
    public let isHybrid: Bool
    @_spi(Verification) public let prefillChunkSize: Int
    let callShapeRule: CallShapeRule?
    public let loadStats: LoadStats
    public var stats = Stats()
    public var measuresPreparation = false

    private var main: EngineFunction?
    private var prefillFunction: EngineFunction?
    private var context: Context
    private let logitsName: String
    private let makeLogits: (Int) -> NDArray
    private var logitsArray: NDArray
    private var logitsRows = 1
    private var logitsOffset = 0
    private(set) var hasLogits = false
    private var rowLayout = LogitRowLayout()
    private var outputRows = OutputRows()
    private var readState = EngineReadState.normal
    private var scratch: [Float]

    public var tokens: [Int32] { context.tokens }
    public var kvCapacity: Int { context.capacity }

    public convenience init(bundle: ModelBundle, contextLimit: Int? = nil) async throws {
        try await self.init(bundle: bundle, contextLimit: contextLimit, markCachedLoadFailure: false)
    }

    convenience init(bundle: ModelBundle, contextLimit: Int?, markCachedLoadFailure: Bool) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let options = Self.specializationOptions()
        let resolved = try await Self.resolveModel(
            query: { try AIModelCache.default.model(for: bundle.modelURL, options: options) },
            fallback: {
                if let width = Self.mainOutputWidth(bundle.modelURL), width != bundle.vocabSize {
                    throw BundleError.notLanguageModel(outputWidth: width, vocabSize: bundle.vocabSize)
                }
                return try await AIModel.specialize(contentsOf: bundle.modelURL, options: options)
            })
        let model = resolved.model

        func function(_ name: String) throws -> InferenceFunction? {
            try Self.loadingFunction(markFailure: markCachedLoadFailure && resolved.cached) {
                try model.loadFunction(named: name)
            }
        }
        guard let descriptor = model.functionDescriptor(for: "main"),
            let main = try function("main")
        else { throw EngineError.missingFunction("main") }
        for name in ["input_ids", "position_ids"] where !descriptor.inputNames.contains(name) {
            throw EngineError.missingInput(name)
        }
        guard let logitsName = descriptor.outputNames.first,
            case .ndArray(let logitsDescriptor) = descriptor.outputDescriptor(of: logitsName),
            logitsDescriptor.scalarType == .float16
        else { throw EngineError.missingOutput }
        if let width = logitsDescriptor.shape.last, width >= 0, width != bundle.vocabSize {
            throw BundleError.notLanguageModel(outputWidth: width, vocabSize: bundle.vocabSize)
        }
        let prefillFunction = model.functionNames.contains("prefill") ? try function("prefill") : nil

        let limit = min(contextLimit ?? bundle.maxContextLength, bundle.maxContextLength)
        var buffers: [StateBuffer] = []
        for name in descriptor.stateNames {
            guard case .ndArray(let state) = descriptor.stateDescriptor(of: name) else {
                throw EngineError.unsupportedState(name)
            }
            buffers.append(try StateBuffer(name: name, descriptor: state, capacity: min(256, limit)))
        }

        let vocabSize = bundle.vocabSize
        self.init(
            vocabSize: vocabSize, contextLimit: limit, states: buffers, capacity: min(256, limit),
            prefillChunkSize: Self.prefillChunkSize(
                modelID: bundle.sourceModelID, assetHash: bundle.mainHash,
                isHybrid: buffers.contains { $0.sequenceDim == nil },
                physicalMemory: ProcessInfo.processInfo.physicalMemory),
            callShapeRule: Self.callShapeRule(modelID: bundle.sourceModelID),
            main: .model(main), prefill: prefillFunction.map(EngineFunction.model), logitsName: logitsName,
            makeLogits: { NDArray(descriptor: logitsDescriptor.resolvingDynamicDimensions([1, $0, vocabSize])) },
            loadStats: {
                LoadStats(
                    cached: resolved.cached,
                    specializeSeconds: resolved.specializeSeconds,
                    totalSeconds: (clock.now - start) / .seconds(1),
                    requestedComputeUnit: Self.computeUnitName(options.preferredComputeUnitKind),
                    expectsFrequentReshapes: options.expectFrequentReshapes,
                    cacheQueryError: resolved.cacheQueryError)
            })
    }

    init(
        vocabSize: Int, contextLimit: Int, states: [StateBuffer], capacity: Int, prefillChunkSize: Int,
        callShapeRule: CallShapeRule?, main: EngineFunction, prefill: EngineFunction?, logitsName: String,
        makeLogits: @escaping (Int) -> NDArray, loadStats: () -> LoadStats
    ) {
        self.main = main
        self.prefillFunction = prefill
        self.logitsName = logitsName
        self.makeLogits = makeLogits
        self.logitsArray = makeLogits(1)
        self.context = Context(buffers: states, capacity: capacity, limit: contextLimit)
        self.vocabSize = vocabSize
        self.contextLimit = contextLimit
        self.hasPrefillFunction = prefill != nil
        self.isHybrid = states.contains { $0.sequenceDim == nil }
        self.prefillChunkSize = prefillChunkSize
        self.callShapeRule = callShapeRule
        self.scratch = [Float](repeating: 0, count: vocabSize)
        self.loadStats = loadStats()
    }

    static func resolveModel<Model>(
        query: () throws -> Model?, fallback: () async throws -> Model
    ) async throws -> (model: Model, cached: Bool, cacheQueryError: String?, specializeSeconds: Double) {
        var queryError: String?
        do {
            if let model = try query() { return (model, true, nil, 0) }
        } catch {
            queryError = String(describing: error)
        }
        let start = ContinuousClock.now
        do {
            let model = try await fallback()
            return (model, false, queryError, (ContinuousClock.now - start) / .seconds(1))
        } catch {
            guard let queryError, !(error is CancellationError) else { throw error }
            throw EngineError.cacheQueryFailed(query: queryError, specialize: String(describing: error))
        }
    }

    static func specializationOptions() -> SpecializationOptions {
        var options = SpecializationOptions.default
        options.expectFrequentReshapes = true
        return options
    }

    static func computeUnitName(_ kind: ComputeUnitKind?) -> String {
        guard let kind else { return "default" }
        switch kind {
        case .cpu: return "cpu"
        case .gpu: return "gpu"
        case .neuralEngine: return "neuralEngine"
        @unknown default: return "other"
        }
    }

    static func mainOutputWidth(_ modelURL: URL) -> Int? {
        let summary = try? AIModelAsset(contentsOf: modelURL).summary(includingStatistics: false)
        return (summary?.functions.first { $0.name == "main" }?.outputs.first?.typeName).flatMap(lastDimension)
    }

    static func lastDimension(_ typeName: String) -> Int? {
        guard typeName.hasSuffix(")"), let shape = typeName.dropLast().split(separator: ",").last else { return nil }
        return shape.split(separator: "\u{D7}").last.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    public static func deleteSpecializationCache(bundle: ModelBundle) throws {
        if let recovery = try PreparedCopyRecovery.forBundle(bundle) {
            try recovery.clear { try deletePreparedEntry(bundle: bundle) }
        } else {
            try deletePreparedEntry(bundle: bundle)
        }
    }

    static func deletePreparedEntry(bundle: ModelBundle) throws {
        let cache = AIModelCache.default
        let options = specializationOptions()
        try cache.deleteEntry(for: bundle.modelURL, options: options)
        guard try cache.model(for: bundle.modelURL, options: options) == nil else {
            throw PreparedCopyError.inUse
        }
    }

    public func prefill(_ input: [Int32], usePrefillFunction: Bool = true) async throws {
        try await prefill(input, usePrefillFunction: usePrefillFunction, onProgress: { _ in })
    }

    public func prefill(
        _ input: [Int32], usePrefillFunction: Bool, onProgress: @Sendable (Int) -> Void
    ) async throws {
        precondition(!input.isEmpty)
        try readState.requireNormal()
        guard let main else { throw EngineError.unloaded }
        try context.checkRoom(input.count)
        let start = ContinuousClock.now
        var rest = input[...]
        onProgress(0)
        if let prefillFunction, usePrefillFunction {
            for length in callLengths(from: context.tokens.count, count: rest.count - 1) {
                let chunk = rest.prefix(length)
                try await forward(prefillFunction, chunk, prefill: true, logits: false)
                stats.prefillTokens += chunk.count
                rest = rest.dropFirst(chunk.count)
                onProgress(input.count - rest.count)
            }
        }
        for length in callLengths(from: context.tokens.count, count: rest.count) {
            let chunk = rest.prefix(length)
            try await forward(main, chunk, prefill: false, logits: true)
            stats.prefillTokens += chunk.count
            rest = rest.dropFirst(chunk.count)
            onProgress(input.count - rest.count)
        }
        stats.prefillSeconds += (ContinuousClock.now - start) / .seconds(1)
    }

    public func step(_ token: Int32) async throws {
        try readState.requireNormal()
        guard let main else { throw EngineError.unloaded }
        try context.checkRoom(1)
        let start = ContinuousClock.now
        try await forward(main, [token][...], prefill: false, logits: true)
        stats.decodeTokens += 1
        stats.decodeSeconds += (ContinuousClock.now - start) / .seconds(1)
    }

    @_spi(Verification) public func callLengths(from position: Int, count: Int) -> [Int] {
        Self.callLengths(from: position, count: count, limit: prefillChunkSize, rule: callShapeRule)
    }

    @_spi(Verification) public func readInOneCall(
        _ chunk: [Int32], usePrefillFunction: Bool = false, outputs names: Set<String> = []
    ) async throws {
        precondition(!chunk.isEmpty)
        try readState.requireNormal()
        guard let main else { throw EngineError.unloaded }
        try context.checkRoom(chunk.count)
        if usePrefillFunction, let prefillFunction {
            let outputs = try Self.rowOutputs(names, of: prefillFunction, except: nil)
            try await forward(prefillFunction, chunk[...], prefill: true, logits: false, outputs: outputs)
        } else {
            let outputs = try Self.rowOutputs(names, of: main, except: logitsName)
            try await forward(main, chunk[...], prefill: false, logits: true, outputs: outputs)
        }
    }

    @_spi(Verification) public func output(_ name: String, row: Int) throws(OutputRowError) -> [Float16] {
        try outputRows.row(row, of: name)
    }

    func readProvisionally(_ input: [Int32], outputs names: Set<String> = []) async throws {
        try readState.requireNormal()
        guard let main else { throw EngineError.unloaded }
        guard !input.isEmpty else { throw ProvisionalReadError.noTokens }
        guard !isHybrid else { throw ProvisionalReadError.fixedState }
        try context.checkRoom(input.count)
        let outputs = try Self.rowOutputs(names, of: main, except: logitsName)
        var read = ProvisionalRead(
            start: context.tokens.count, previousLogits: hasLogits ? logits() : nil, previousOutputs: outputRows,
            outputs: outputs.mapValues { (make: $0, rows: []) })
        var rest = input[...]
        for length in callLengths(from: context.tokens.count, count: input.count) {
            let chunk = rest.prefix(length)
            do {
                try await forward(main, chunk, prefill: false, logits: true, outputs: outputs)
            } catch {
                readState = .needsReset
                hasLogits = false
                throw error
            }
            do {
                for row in 0..<chunk.count {
                    read.logits.append(try logits(row: row))
                    for name in outputs.keys { read.outputs[name]?.rows.append(try outputRows.row(row, of: name)) }
                }
            } catch {
                undo(read)
                throw error
            }
            guard !Task.isCancelled else {
                undo(read)
                throw CancellationError()
            }
            rest = rest.dropFirst(chunk.count)
        }
        readState = .provisional(read)
        hasLogits = false
        rowLayout.clear()
        outputRows = OutputRows()
    }

    func provisionalLogits(row: Int) throws(ProvisionalReadError) -> [Float16] {
        let rows = try readState.provisionalRead().logits
        guard rows.indices.contains(row) else { throw .rowOutOfRange(row: row, rows: rows.count) }
        return rows[row]
    }

    func provisionalToken(row: Int) throws(ProvisionalReadError) -> Int32 {
        let values = try provisionalLogits(row: row)
        return values.withUnsafeBufferPointer { Self.argmax($0, scratch: &scratch) }
    }

    func provisionalOutput(_ name: String, row: Int) throws(ProvisionalReadError) -> [Float16] {
        guard let rows = try readState.provisionalRead().outputs[name]?.rows else { throw .notRead(name) }
        guard rows.indices.contains(row) else { throw .rowOutOfRange(row: row, rows: rows.count) }
        return rows[row]
    }

    func keep(_ count: Int) throws(ProvisionalReadError) {
        let read = try readState.provisionalRead()
        guard (1...read.logits.count).contains(count) else {
            throw .countOutOfRange(count: count, read: read.logits.count)
        }
        context.truncate(to: read.start + count)
        setLogits(read.logits[count - 1])
        hasLogits = true
        outputRows = OutputRows(
            arrays: read.outputs.map { name, output in (name, Self.oneRow(output.make, output.rows[count - 1])) },
            isRead: true)
        rowLayout.clear()
        readState = .normal
    }

    func discard() throws(ProvisionalReadError) {
        undo(try readState.provisionalRead())
    }

    private func undo(_ read: ProvisionalRead) {
        context.truncate(to: read.start)
        if let previous = read.previousLogits { setLogits(previous) }
        hasLogits = read.previousLogits != nil
        outputRows = read.previousOutputs
        rowLayout.clear()
        readState = .normal
    }

    private func setLogits(_ values: [Float16]) {
        logitsArray = Self.oneRow(makeLogits, values)
        logitsRows = 1
        logitsOffset = 0
    }

    private static func oneRow(_ make: (Int) -> NDArray, _ values: [Float16]) -> NDArray {
        var array = make(1)
        array.mutableView(as: Float16.self).withUnsafeMutablePointer { pointer, _, _ in
            for (index, value) in values.enumerated() { pointer[index] = value }
        }
        return array
    }

    static func rowOutputs(
        _ names: Set<String>, of function: EngineFunction, except logits: String?
    ) throws(OutputRowError) -> [String: (Int) -> NDArray] {
        guard !names.isEmpty else { return [:] }
        let table = function.outputs
        try OutputRows.check(names, outputNames: table.map(\.name), except: logits)
        var outputs: [String: (Int) -> NDArray] = [:]
        for name in names {
            guard let output = table.first(where: { $0.name == name })?.array,
                OutputRows.readable(output.scalarType, shape: output.shape)
            else { throw .unreadableOutput(name) }
            outputs[name] = output.make
        }
        return outputs
    }

    public func generate(
        _ input: [Int32],
        maxTokens: Int,
        stopTokens: Set<Int32>,
        onToken: (Int32) -> Void = { _ in }
    ) async throws -> [Int32] {
        try await prefill(input)
        var output: [Int32] = []
        while true {
            let token = greedyToken()
            output.append(token)
            onToken(token)
            if output.count >= maxTokens || stopTokens.contains(token) { return output }
            try await step(token)
        }
    }

    public func greedyToken() -> Int32 {
        withLogits { Self.argmax($0, scratch: &scratch) }
    }

    public func logits() -> [Float16] {
        withLogits { Array($0) }
    }

    @_spi(Verification) public func logits(row: Int) throws(LogitRowError) -> [Float16] {
        let offset = try rowLayout.offset(ofRow: row)
        return withLogits(at: offset) { Array($0) }
    }

    func stateCopy(_ name: String, layer: Int?, positions: Range<Int>) throws -> NDArray {
        try readState.requireNormal()
        guard main != nil else { throw EngineError.unloaded }
        guard let state = context.buffers.first(where: { $0.name == name }) else {
            throw StateCopyError.missingState(name)
        }
        guard let dim = state.sequenceDim, let width = StateBuffer.elementSize(state.scalarType) else {
            throw StateCopyError.fixedState(name)
        }
        guard dim > 0 else { throw StateCopyError.noLayers(name) }
        let layer = layer ?? state.shape[0] - 1
        guard (0..<state.shape[0]).contains(layer) else {
            throw StateCopyError.layerOutOfRange(layer: layer, layers: state.shape[0])
        }
        guard !positions.isEmpty else { throw StateCopyError.noPositions }
        guard positions.lowerBound >= 0, positions.upperBound <= context.tokens.count else {
            throw StateCopyError.positionsOutOfRange(positions, tokens: context.tokens.count)
        }
        var shape = state.shape
        shape[0] = 1
        shape[dim] = positions.count
        var start = [Int](repeating: 0, count: shape.count)
        start[0] = layer
        start[dim] = positions.lowerBound
        var copy = NDArray(shape: shape, scalarType: state.scalarType)
        let ranges = StateBuffer.copyRanges(
            shape: shape, start: start, strides: state.strides, newStrides: copy.strides, width: width)
        state.withBytes { source in
            copy.mutableRawView().withUnsafeMutableBytes { target, _, _ in
                for range in ranges {
                    (target + range.target.lowerBound).copyMemory(
                        from: source + range.source.lowerBound, byteCount: range.source.count)
                }
            }
        }
        return copy
    }

    public func checkpoint() -> Checkpoint {
        guard case .normal = readState else { preconditionFailure("no checkpoint during a provisional read") }
        var point = context.checkpoint()
        if hasLogits { point.logits = logits() }
        return point
    }

    public func restore(_ checkpoint: Checkpoint) throws {
        try readState.requireNormal()
        rowLayout.clear()
        outputRows = OutputRows()
        try context.restore(checkpoint)
        hasLogits = checkpoint.logits.count == vocabSize
        guard hasLogits else { return }
        var array = makeLogits(1)
        array.mutableView(as: Float16.self).withUnsafeMutablePointer { pointer, _, _ in
            checkpoint.logits.withUnsafeBufferPointer { pointer.update(from: $0.baseAddress!, count: $0.count) }
        }
        logitsArray = array
        logitsRows = 1
        logitsOffset = 0
    }

    public func reset() {
        context.reset()
        hasLogits = false
        rowLayout.clear()
        outputRows = OutputRows()
        readState = .normal
    }

    public func unload() {
        main = nil
        prefillFunction = nil
        context.buffers = []
        context.tokens = []
        context.releaseInputs()
        logitsArray = NDArray(shape: [1], scalarType: .float16)
        hasLogits = false
        rowLayout.clear()
        outputRows = OutputRows()
        readState = .normal
    }

    func withLogits<R>(_ body: (UnsafeBufferPointer<Float16>) -> R) -> R {
        precondition(hasLogits, "no logits for the current position")
        return withLogits(at: logitsOffset, body)
    }

    private func withLogits<R>(at offset: Int, _ body: (UnsafeBufferPointer<Float16>) -> R) -> R {
        let array = logitsArray
        return array.view(as: Float16.self).withUnsafePointer { pointer, _, _ in
            body(UnsafeBufferPointer(start: pointer + offset, count: vocabSize))
        }
    }

    private func forward(
        _ function: EngineFunction, _ chunk: ArraySlice<Int32>, prefill: Bool, logits: Bool,
        outputs: [String: (Int) -> NDArray] = [:]
    ) async throws {
        let prepareStart = measuresPreparation ? ContinuousClock.now : nil
        rowLayout.clear()
        outputRows = OutputRows(arrays: outputs.map { name, make in (name, make(chunk.count)) })
        let end = context.tokens.count + chunk.count
        context.reserve(end)
        context.writeInputs(chunk)
        if logits {
            if logitsRows != chunk.count {
                logitsArray = makeLogits(chunk.count)
                logitsRows = chunk.count
            }
            logitsOffset = (chunk.count - 1) * logitsArray.strides[1]
        }
        let call = EngineCall(usesPrefillFunction: prefill, tokenCount: chunk.count, end: end, writesLogits: logits)
        switch function {
        case .model(let model): try await run(model, call, preparedSince: prepareStart)
        case .fake(let fake, _): try fake(call, &context, &logitsArray, &outputRows)
        }
        context.tokens.append(contentsOf: chunk)
        hasLogits = logits
        outputRows.isRead = true
        if logits {
            rowLayout.update(
                rows: chunk.count, strides: logitsArray.strides, interleaved: logitsArray.interleaveLayout != nil)
        }
    }

    private func run(
        _ function: InferenceFunction, _ call: EngineCall, preparedSince prepareStart: ContinuousClock.Instant?
    ) async throws {
        let inputTokens = context.inputTokens
        let positions = context.positions
        var inputs = InferenceFunction.Inputs()
        inputs.insert(inputTokens.rawView().slice(at: [0..<1, 0..<call.tokenCount]), for: "input_ids")
        inputs.insert(positions.rawView().slice(at: [0..<1, 0..<call.end]), for: "position_ids")
        var stateViews = InferenceFunction.MutableViews()
        for index in context.buffers.indices {
            let name = context.buffers[index].name
            stateViews.insert(
                unsafe _overrideLifetime(context.buffers[index].array.mutableRawView(), borrowing: self), for: name)
        }
        var outputViews = InferenceFunction.MutableViews()
        if call.writesLogits {
            outputViews.insert(unsafe _overrideLifetime(logitsArray.mutableRawView(), borrowing: self), for: logitsName)
        }
        for index in outputRows.arrays.indices {
            let name = outputRows.arrays[index].name
            outputViews.insert(
                unsafe _overrideLifetime(outputRows.arrays[index].array.mutableRawView(), borrowing: self), for: name)
        }
        if let prepareStart { stats.prepareSeconds += (ContinuousClock.now - prepareStart) / .seconds(1) }
        _ = try await function.run(inputs: inputs, states: stateViews, outputViews: outputViews)
    }

    static func argmax(_ values: UnsafeBufferPointer<Float16>, scratch: inout [Float]) -> Int32 {
        precondition(scratch.count >= values.count)
        var index: vDSP_Length = 0
        var maximum: Float = 0
        scratch.withUnsafeMutableBufferPointer { floats in
            for i in values.indices { floats[i] = Float(values[i]) }
            vDSP_maxvi(floats.baseAddress!, 1, &maximum, &index, vDSP_Length(values.count))
        }
        return Int32(index)
    }

    static func grownCapacity(current: Int, needed: Int, limit: Int) -> Int {
        var capacity = max(current, 1)
        while capacity < needed { capacity = min(capacity * 2, limit) }
        return capacity
    }
}

struct StateBuffer {
    let name: String
    let scalarType: NDArray.ScalarType
    let sequenceDim: Int?
    let layout: @Sendable ([Int]) -> (strides: [Int], byteCount: Int)
    var shape: [Int]
    var strides: [Int]
    var byteCount: Int
    var array: NDArray

    init(
        name: String,
        scalarType: NDArray.ScalarType,
        sequenceDim: Int?,
        shape: [Int],
        layout: @escaping @Sendable ([Int]) -> (strides: [Int], byteCount: Int)
    ) {
        self.name = name
        self.scalarType = scalarType
        self.sequenceDim = sequenceDim
        self.layout = layout
        self.shape = shape
        (strides, byteCount) = layout(shape)
        array = NDArray(shape: shape, scalarType: scalarType, strides: strides)
        if sequenceDim == nil { zero() }
    }

    init(name: String, descriptor: NDArrayDescriptor, capacity: Int) throws {
        let dynamic = descriptor.shape.indices.filter { descriptor.shape[$0] < 0 }
        guard dynamic.count <= 1, dynamic.isEmpty || Self.elementSize(descriptor.scalarType) != nil else {
            throw EngineError.unsupportedState(name)
        }
        self.init(
            name: name,
            scalarType: descriptor.scalarType,
            sequenceDim: dynamic.first,
            shape: descriptor.shape.map { $0 < 0 ? capacity : $0 }
        ) { shape in
            let resolved = descriptor.resolvingDynamicDimensions(shape)
            return (resolved.preferredStrides, resolved.minimumByteCount)
        }
    }

    static func elementSize(_ type: NDArray.ScalarType) -> Int? {
        switch type {
        case .float16, .bfloat16: 2
        case .float32: 4
        default: nil
        }
    }

    func withBytes<R>(_ body: (UnsafeRawPointer) -> R) -> R {
        array.rawView().withUnsafeBytes { pointer, _, _ in body(pointer) }
    }

    mutating func withMutableBytes<R>(_ body: (UnsafeMutableRawPointer) -> R) -> R {
        array.mutableRawView().withUnsafeMutableBytes { pointer, _, _ in body(pointer) }
    }

    mutating func zero() {
        let count = byteCount
        withMutableBytes { _ = memset($0, 0, count) }
    }

    static func growthRanges(
        shape: [Int], strides: [Int], newStrides: [Int], dim: Int, width: Int
    ) -> [(source: Range<Int>, target: Range<Int>)] {
        let length = (dim..<shape.count).reduce(1) { $0 + (shape[$1] - 1) * strides[$1] } * width
        let starts = (0..<dim).reduce([(0, 0)]) { partial, axis in
            partial.flatMap { start in
                (0..<shape[axis]).map { (start.0 + $0 * strides[axis], start.1 + $0 * newStrides[axis]) }
            }
        }
        return starts.map { from, to in
            (source: from * width..<from * width + length, target: to * width..<to * width + length)
        }
    }

    static func copyRanges(
        shape: [Int], start: [Int], strides: [Int], newStrides: [Int], width: Int
    ) -> some Sequence<(source: Range<Int>, target: Range<Int>)> {
        let outer =
            shape.indices.last { axis in
                let inner = shape[(axis + 1)...].reduce(1, *)
                return strides[axis] != inner || newStrides[axis] != inner
            }.map { $0 + 1 } ?? 0
        let length = shape[outer...].reduce(width, *)
        let base = zip(start, strides).reduce(0) { $0 + $1.0 * $1.1 } * width
        return (0..<shape[..<outer].reduce(1, *)).lazy.map { number in
            var rest = number
            var from = base
            var to = 0
            for axis in (0..<outer).reversed() {
                from += rest % shape[axis] * strides[axis] * width
                to += rest % shape[axis] * newStrides[axis] * width
                rest /= shape[axis]
            }
            return (source: from..<from + length, target: to..<to + length)
        }
    }

    mutating func grow(to capacity: Int) {
        guard let dim = sequenceDim, let width = Self.elementSize(scalarType) else { return }
        var newShape = shape
        newShape[dim] = capacity
        let (newStrides, newByteCount) = layout(newShape)
        var newArray = NDArray(shape: newShape, scalarType: scalarType, strides: newStrides)
        let ranges = Self.growthRanges(shape: shape, strides: strides, newStrides: newStrides, dim: dim, width: width)
        withBytes { source in
            newArray.mutableRawView().withUnsafeMutableBytes { target, _, _ in
                for range in ranges {
                    (target + range.target.lowerBound).copyMemory(
                        from: source + range.source.lowerBound, byteCount: range.source.count)
                }
            }
        }
        shape = newShape
        strides = newStrides
        byteCount = newByteCount
        array = newArray
    }
}

struct Context {
    var buffers: [StateBuffer]
    var capacity: Int
    let limit: Int
    var tokens: [Int32] = []
    var inputTokens = NDArray(shape: [1, 0], scalarType: .int32)
    var positions = NDArray(shape: [1, 0], scalarType: .int32)
    var writtenPositions = 0

    func checkRoom(_ count: Int) throws {
        guard tokens.count + count <= limit else {
            throw EngineError.contextOverflow(needed: tokens.count + count, limit: limit)
        }
    }

    mutating func reserve(_ count: Int) {
        guard count > capacity else { return }
        let grown = Engine.grownCapacity(current: capacity, needed: count, limit: limit)
        for index in buffers.indices { buffers[index].grow(to: grown) }
        capacity = grown
    }

    func checkpoint() -> Engine.Checkpoint {
        Engine.Checkpoint(
            tokens: tokens,
            fixedStates: buffers.filter { $0.sequenceDim == nil }.map { state in
                state.withBytes { Data(bytes: $0, count: state.byteCount) }
            })
    }

    mutating func restore(_ checkpoint: Engine.Checkpoint) throws {
        let fixed = buffers.indices.filter { buffers[$0].sequenceDim == nil }
        guard tokens.starts(with: checkpoint.tokens),
            fixed.map({ buffers[$0].byteCount }) == checkpoint.fixedStates.map(\.count)
        else { throw EngineError.checkpointMismatch }
        for (index, data) in zip(fixed, checkpoint.fixedStates) {
            buffers[index].withMutableBytes { target in
                data.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            }
        }
        tokens = checkpoint.tokens
    }

    mutating func writeInputs(_ chunk: ArraySlice<Int32>) {
        let end = tokens.count + chunk.count
        if inputTokens.shape[1] < chunk.count { inputTokens = grownRow(inputTokens, needed: chunk.count) }
        inputTokens.mutableView(as: Int32.self).withUnsafeMutablePointer { pointer, _, _ in
            for (offset, token) in chunk.enumerated() { pointer[offset] = token }
        }
        if positions.shape[1] < end {
            positions = grownRow(positions, needed: end)
            writtenPositions = 0
        }
        let written = writtenPositions
        guard written < end else { return }
        positions.mutableView(as: Int32.self).withUnsafeMutablePointer { pointer, _, _ in
            for index in written..<end { pointer[index] = Int32(index) }
        }
        writtenPositions = end
    }

    private func grownRow(_ row: NDArray, needed: Int) -> NDArray {
        let width = Engine.grownCapacity(current: row.shape[1], needed: needed, limit: limit)
        return NDArray(shape: [1, width], scalarType: .int32)
    }

    mutating func truncate(to count: Int) {
        tokens.removeLast(tokens.count - count)
    }

    mutating func releaseInputs() {
        inputTokens = NDArray(shape: [1, 0], scalarType: .int32)
        positions = NDArray(shape: [1, 0], scalarType: .int32)
        writtenPositions = 0
    }

    mutating func reset() {
        tokens = []
        writtenPositions = 0
        for index in buffers.indices where buffers[index].sequenceDim == nil { buffers[index].zero() }
    }
}
