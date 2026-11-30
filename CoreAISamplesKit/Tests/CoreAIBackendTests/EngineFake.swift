import CoreAI

@testable import CoreAIBackend

final class EngineFake {
    var calls: [EngineCall] = []
    var keyValueRanges: [[Int]] = []
    var made: [String] = []
    var failure: (call: Int, afterWriting: Bool)?
    var failureError: any Error = EngineFakeError.requested
    var cancelsAt: Int?
    var sentinelBeyondEnd = false
    var logitDivisor: Float16 = 1

    func engine(
        contextLimit: Int = 64, capacity: Int = 4, chunk: Int = 4, rule: Engine.CallShapeRule? = nil,
        prefillFunction: Bool = true, fixedState: Bool = true, layout: (rowPadding: Int, elementStride: Int)? = nil,
        keyLayout: (rowPadding: Int, elementStride: Int) = (0, 1)
    ) -> Engine {
        let keyRow = 3 * keyLayout.elementStride + keyLayout.rowPadding
        var states = [
            StateBuffer(name: "k", scalarType: .float16, sequenceDim: 1, shape: [2, capacity, 3]) { shape in
                ([shape[1] * keyRow, keyRow, keyLayout.elementStride], shape[1] * keyRow * 4)
            },
            StateBuffer(name: "v", scalarType: .float32, sequenceDim: 0, shape: [capacity, 2]) { shape in
                ([4, 1], shape[0] * 16)
            },
        ]
        if fixedState {
            states.append(StateBuffer(name: "s", scalarType: .float16, sequenceDim: nil, shape: [4]) { _ in ([1], 8) })
        }
        let run: EngineFunction.Run = { [self] call, context, logits, outputs in
            try self.run(call, &context, &logits, &outputs)
        }
        let main = EngineFunction.fake(
            run,
            outputs: [
                ("logits", (.float16, [1, -1, 7], Self.rows(width: 7, layout: layout))),
                ("hidden", (.float16, [1, -1, 4], Self.rows(width: 4, layout: layout))),
                ("mask", (.float32, [1, -1, 4], { NDArray(shape: [1, $0, 4], scalarType: .float32) })),
            ])
        let prefill = EngineFunction.fake(
            run, outputs: [("tap", (.float16, [1, -1, 6], Self.rows(width: 6, layout: layout)))])
        let logits = Self.rows(width: 7, layout: layout)
        return Engine(
            vocabSize: 7, contextLimit: contextLimit, states: states, capacity: capacity, prefillChunkSize: chunk,
            callShapeRule: rule, main: main, prefill: prefillFunction ? prefill : nil, logitsName: "logits",
            makeLogits: { [self] rows in
                made.append("logits \(rows)")
                return logits(rows)
            },
            loadStats: { [self] in
                made.append("load statistics")
                return Engine.LoadStats(
                    cached: false, specializeSeconds: 1, totalSeconds: 2, requestedComputeUnit: nil,
                    expectsFrequentReshapes: nil, cacheQueryError: nil)
            })
    }

    private static func rows(width: Int, layout: (rowPadding: Int, elementStride: Int)?) -> (Int) -> NDArray {
        guard let layout else { return { NDArray(shape: [1, $0, width], scalarType: .float16) } }
        let rowStride = width * layout.elementStride + layout.rowPadding
        return {
            NDArray(
                shape: [1, $0, width], scalarType: .float16, strides: [$0 * rowStride, rowStride, layout.elementStride])
        }
    }

    private func run(
        _ call: EngineCall, _ context: inout Context, _ logits: inout NDArray, _ outputs: inout OutputRows
    ) throws {
        calls.append(call)
        let callIndex = calls.count - 1
        if let failure, failure.call == callIndex, !failure.afterWriting { throw failureError }
        let offset = call.end - call.tokenCount
        guard let k = context.buffers.firstIndex(where: { $0.name == "k" }),
            let v = context.buffers.firstIndex(where: { $0.name == "v" }),
            offset >= 0, call.tokenCount <= context.inputTokens.shape[1], call.end <= context.positions.shape[1],
            call.end <= context.buffers[k].array.shape[1], call.end <= context.buffers[v].array.shape[0],
            !call.writesLogits || logits.shape[1] == call.tokenCount,
            outputs.arrays.allSatisfy({ $0.array.shape[1] == call.tokenCount })
        else { throw EngineFakeError.outOfRange }
        let s = context.buffers.firstIndex(where: { $0.name == "s" })
        if sentinelBeyondEnd {
            for position in offset..<context.buffers[k].array.shape[1] {
                for head in 0..<2 {
                    for column in 0..<3 { Self.write(&context.buffers[k].array, [head, position, column], 1999) }
                }
                for column in 0..<2 { Self.write(&context.buffers[v].array, [position, column], 1999) }
            }
        }
        var range: [Int] = []
        for head in 0..<2 {
            for position in 0..<offset {
                range += try (0..<3).map { try Self.value(context.buffers[k].array, [head, position, $0]) }
            }
        }
        for position in 0..<offset {
            range += try (0..<2).map { try Self.value(context.buffers[v].array, [position, $0]) }
        }
        keyValueRanges.append(range)
        let tokens = try (0..<call.tokenCount).map { try Self.value(context.inputTokens, [0, $0]) }
        let positions = try (0..<call.end).map { try Self.value(context.positions, [0, $0]) }
        for (row, token) in tokens.enumerated() {
            for head in 0..<2 {
                for column in 0..<3 {
                    Self.write(&context.buffers[k].array, [head, offset + row, column], token * 3 + head * 5 + column)
                }
            }
            for column in 0..<2 { Self.write(&context.buffers[v].array, [offset + row, column], token * 7 + column) }
        }
        var fixed = [0, 0, 0, 0]
        if let s { fixed = try (0..<4).map { try Self.value(context.buffers[s].array, [$0]) } }
        var sum = 0
        var trail = 0
        for position in 0..<call.end {
            sum +=
                try Self.value(context.buffers[k].array, [0, position, 0])
                + Self.value(context.buffers[k].array, [1, position, 2])
                + Self.value(context.buffers[v].array, [position, 1])
            trail = (trail * 3 + positions[position] + 1) % 509
            guard position >= offset else { continue }
            let row = position - offset
            if s != nil { fixed = fixed.indices.map { (fixed[$0] * 3 + tokens[row] + $0) % 251 } }
            if call.writesLogits {
                for column in 0..<logits.shape[2] {
                    let value = (sum + trail * 17 + fixed[column % 4] * 19 + column * 23) % 1009
                    Self.write(&logits, [0, row, column], value, divisor: logitDivisor)
                }
            }
            for index in outputs.arrays.indices {
                let salt = ["hidden": 1, "tap": 2][outputs.arrays[index].name] ?? 0
                for column in 0..<outputs.arrays[index].array.shape[2] {
                    let value = (sum * 2 + trail * 31 + fixed[column % 4] + column * 29 + salt) % 1013
                    Self.write(&outputs.arrays[index].array, [0, row, column], value)
                }
            }
        }
        if let s { for index in fixed.indices { Self.write(&context.buffers[s].array, [index], fixed[index]) } }
        if let failure, failure.call == callIndex, failure.afterWriting { throw failureError }
        if cancelsAt == callIndex { withUnsafeCurrentTask { $0?.cancel() } }
    }

    private static func value(_ array: NDArray, _ index: [Int]) throws -> Int {
        let offset = zip(index, array.strides).reduce(0) { $0 + $1.0 * $1.1 }
        let scalarType = array.scalarType
        let raw = array.rawView().withUnsafeBytes { pointer, _, _ in
            switch scalarType {
            case .int32: Double(pointer.load(fromByteOffset: offset * 4, as: Int32.self))
            case .float32: Double(pointer.load(fromByteOffset: offset * 4, as: Float.self))
            default: Double(pointer.load(fromByteOffset: offset * 2, as: Float16.self))
            }
        }
        guard let value = Int(exactly: raw) else { throw EngineFakeError.notAnInteger }
        return value
    }

    private static func write(_ array: inout NDArray, _ index: [Int], _ value: Int, divisor: Float16 = 1) {
        let offset = zip(index, array.strides).reduce(0) { $0 + $1.0 * $1.1 }
        let isFloat32 = array.scalarType == .float32
        array.mutableRawView().withUnsafeMutableBytes { pointer, _, _ in
            if isFloat32 {
                pointer.storeBytes(of: Float(value) / Float(divisor), toByteOffset: offset * 4, as: Float.self)
            } else {
                pointer.storeBytes(of: Float16(value) / divisor, toByteOffset: offset * 2, as: Float16.self)
            }
        }
    }
}
