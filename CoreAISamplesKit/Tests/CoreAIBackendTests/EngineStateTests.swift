import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct EngineStateTests {
    typealias Layout = (rowPadding: Int, elementStride: Int)?
    typealias Row = (logits: [Float16], hidden: [Float16], tap: [Float16])

    static let layouts: [Layout] = [nil, (rowPadding: 3, elementStride: 1)]

    private static func expected(_ history: [Int32]) -> [Row] {
        var rows: [Row] = []
        var sum = 0
        var positionTrail = 0
        var fixed = [0, 0, 0, 0]
        for (position, token) in history.map({ Int($0) }).enumerated() {
            sum += 13 * token + 8
            positionTrail = (3 * positionTrail + position + 1) % 509
            fixed = (0..<4).map { (3 * fixed[$0] + token + $0) % 251 }
            let total = sum
            let trail = positionTrail
            let state = fixed
            rows.append(
                (
                    logits: (0..<7).map { Float16((total + 17 * trail + 19 * state[$0 % 4] + 23 * $0) % 1009) },
                    hidden: (0..<4).map { Float16((2 * total + 31 * trail + state[$0 % 4] + 29 * $0 + 1) % 1013) },
                    tap: (0..<6).map { Float16((2 * total + 31 * trail + state[$0 % 4] + 29 * $0 + 2) % 1013) }
                ))
        }
        return rows
    }

    private static func lastLogits(_ engine: Engine) throws -> [Float16] {
        try #require(engine.hasLogits)
        return engine.logits()
    }

    private static func main(_ count: Int, _ end: Int) -> EngineCall {
        EngineCall(usesPrefillFunction: false, tokenCount: count, end: end, writesLogits: true)
    }

    private static func prefill(_ count: Int, _ end: Int) -> EngineCall {
        EngineCall(usesPrefillFunction: true, tokenCount: count, end: end, writesLogits: false)
    }

    @Test(
        "Prefill with main alone reads the input in calls of the chunk size, and its tokens and the logits of the last position follow the sequential history",
        arguments: layouts)
    func prefillWithMainAloneFollowsTheHistory(layout: Layout) async throws {
        let fake = EngineFake()
        let engine = fake.engine(prefillFunction: false, layout: layout)
        let input = (1...10).map { Int32($0 * 3) }
        try await engine.prefill(input)
        #expect(fake.calls == [Self.main(4, 4), Self.main(4, 8), Self.main(2, 10)])
        #expect(engine.tokens == input)
        #expect(engine.isHybrid && !engine.hasPrefillFunction)
        #expect(engine.stats.prefillTokens == 10)
        #expect(try Self.lastLogits(engine) == Self.expected(input).last?.logits)
    }

    @Test(
        "With a prefill function, prefill reads all but the last token with it and the last token with main, and main reads everything when the prefill function is not used"
    )
    func prefillFunctionLeavesTheLastTokenToMain() async throws {
        let input = (1...10).map { Int32($0 * 5) }
        let fake = EngineFake()
        let engine = fake.engine()
        try await engine.prefill(input)
        #expect(fake.calls == [Self.prefill(4, 4), Self.prefill(4, 8), Self.prefill(1, 9), Self.main(1, 10)])
        #expect(engine.tokens == input)
        #expect(try Self.lastLogits(engine) == Self.expected(input).last?.logits)

        let mainFake = EngineFake()
        let mainOnly = mainFake.engine()
        try await mainOnly.prefill(input, usePrefillFunction: false)
        #expect(mainFake.calls == [Self.main(4, 4), Self.main(4, 8), Self.main(2, 10)])
        #expect(try Self.lastLogits(mainOnly) == Self.expected(input).last?.logits)
    }

    @Test(
        "Reading one token at a time after a prefill gives the logits of the sequential history at every step and counts the prefill and decode tokens"
    )
    func stepsFollowTheHistory() async throws {
        let fake = EngineFake()
        let engine = fake.engine()
        var history: [Int32] = [9, 4, 7]
        try await engine.prefill(history)
        let steps: [Int32] = [11, 2, 30, 8, 5, 19]
        for token in steps {
            try await engine.step(token)
            history.append(token)
            #expect(engine.tokens == history)
            #expect(try Self.lastLogits(engine) == Self.expected(history).last?.logits)
        }
        #expect(
            fake.calls.suffix(6) == [
                Self.main(1, 4), Self.main(1, 5), Self.main(1, 6), Self.main(1, 7), Self.main(1, 8), Self.main(1, 9),
            ])
        #expect(engine.stats.prefillTokens == 3)
        #expect(engine.stats.decodeTokens == 6)
    }

    @Test(
        "Reading in one call keeps the logits and the outputs of every row of that call as in the sequential history, with packed rows and with padding between rows",
        arguments: layouts)
    func readInOneCallKeepsEveryRow(layout: Layout) async throws {
        let fake = EngineFake()
        let engine = fake.engine(layout: layout)
        let first: [Int32] = [3, 1, 4, 1, 5]
        let second: [Int32] = [9, 2, 6]
        let rows = Self.expected(first + second + [8, 8])
        try await engine.readInOneCall(first, outputs: ["hidden"])
        #expect(try (0..<5).map { try engine.logits(row: $0) } == rows[0..<5].map { $0.logits })
        #expect(try (0..<5).map { try engine.output("hidden", row: $0) } == rows[0..<5].map { $0.hidden })
        #expect(try Self.lastLogits(engine) == rows[4].logits)
        #expect(throws: LogitRowError.rowOutOfRange(row: 5, rows: 5)) { try engine.logits(row: 5) }
        #expect(throws: OutputRowError.rowOutOfRange(row: 5, rows: 5)) { try engine.output("hidden", row: 5) }

        try await engine.readInOneCall(second)
        #expect(try (0..<3).map { try engine.logits(row: $0) } == rows[5..<8].map { $0.logits })

        try await engine.readInOneCall([8, 8], usePrefillFunction: true, outputs: ["tap"])
        #expect(!engine.hasLogits)
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(try (0..<2).map { try engine.output("tap", row: $0) } == rows[8..<10].map { $0.tap })
        #expect(fake.calls == [Self.main(5, 5), Self.main(3, 8), Self.prefill(2, 10)])
        #expect(engine.tokens == first + second + [8, 8])
    }

    @Test(
        "Output rows stay readable only until the next read, reset, restore or unload, and a name that the function does not have, the logits of main or an output that cannot be read by row is refused before the call without changing the engine"
    )
    func outputRowsFollowTheLastCall() async throws {
        let fake = EngineFake()
        let engine = fake.engine()
        let rows = Self.expected([5, 6, 7])
        try await engine.readInOneCall([5, 6, 7], outputs: ["hidden"])
        for (names, refused) in [(["logits"], "logits"), (["hidden", "missing"], "missing"), (["mask"], "mask")]
            as [(Set<String>, String)]
        {
            await #expect(throws: OutputRowError.unreadableOutput(refused)) {
                try await engine.readInOneCall([8], outputs: names)
            }
        }
        await #expect(throws: OutputRowError.unreadableOutput("hidden")) {
            try await engine.readInOneCall([8], usePrefillFunction: true, outputs: ["hidden"])
        }
        #expect(fake.calls == [Self.main(3, 3)])
        #expect(engine.tokens == [5, 6, 7])
        #expect(try engine.output("hidden", row: 2) == rows[2].hidden)
        #expect(try engine.logits(row: 2) == rows[2].logits)

        try await engine.readInOneCall([8])
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        try await engine.readInOneCall([9], outputs: ["hidden"])
        #expect(throws: OutputRowError.notRead("tap")) { try engine.output("tap", row: 0) }

        let point = engine.checkpoint()
        try await engine.readInOneCall([10], outputs: ["hidden"])
        try engine.restore(point)
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }

        try await engine.readInOneCall([10], outputs: ["hidden"])
        engine.reset()
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }

        try await engine.readInOneCall([11], outputs: ["hidden"])
        engine.unload()
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
    }

    @Test(
        "A row of the logits or of an output whose last axis has a stride other than one is refused as not contiguous"
    )
    func stridedLastAxisIsRefused() async throws {
        let engine = EngineFake().engine(layout: (rowPadding: 0, elementStride: 2))
        try await engine.readInOneCall([1, 2], outputs: ["hidden"])
        #expect(throws: LogitRowError.nonContiguousRows) { try engine.logits(row: 0) }
        #expect(throws: OutputRowError.nonContiguousRows("hidden")) { try engine.output("hidden", row: 0) }
    }

    @Test(
        "Growing the state capacity several times, in one call and one token at a time, keeps the rows written before each growth"
    )
    func growingTheCapacityKeepsEarlierRows() async throws {
        let engine = EngineFake().engine(contextLimit: 40, capacity: 2)
        var history: [Int32] = [5, 6]
        try await engine.readInOneCall(history)
        #expect(engine.kvCapacity == 2)
        let call = (10..<20).map { Int32($0) }
        try await engine.readInOneCall(call)
        history += call
        #expect(engine.kvCapacity == 16)
        #expect(try (0..<10).map { try engine.logits(row: $0) } == Self.expected(history)[2..<12].map { $0.logits })
        var capacities: [Int] = []
        for token in Int32(30)..<Int32(35) {
            try await engine.step(token)
            history.append(token)
            capacities.append(engine.kvCapacity)
            #expect(try Self.lastLogits(engine) == Self.expected(history).last?.logits)
        }
        #expect(capacities == [16, 16, 16, 16, 32])
    }

    @Test(
        "Restoring a checkpoint brings back its tokens, fixed state and logits so that reading on matches the history that never went past it, and a checkpoint that is not a prefix is refused"
    )
    func restoreReturnsToTheCheckpoint() async throws {
        let engine = EngineFake().engine()
        let start: [Int32] = [4, 8, 15, 16, 23]
        try await engine.prefill(start)
        let point = engine.checkpoint()
        #expect(point.tokens == start)
        #expect(point.stateBytes == 8)
        try await engine.prefill([42, 7, 7])
        try await engine.step(3)
        try engine.restore(point)
        #expect(engine.tokens == start)
        #expect(try Self.lastLogits(engine) == Self.expected(start).last?.logits)
        let next: [Int32] = [1, 2, 3]
        try await engine.prefill(next)
        try await engine.step(9)
        #expect(try Self.lastLogits(engine) == Self.expected(start + next + [9]).last?.logits)

        engine.reset()
        try await engine.prefill([4, 8, 99])
        #expect(throws: EngineError.checkpointMismatch) { try engine.restore(point) }
        #expect(engine.tokens == [4, 8, 99])
    }

    @Test(
        "After a reset, reading another sequence gives the history of that sequence alone, with the fixed state at zero"
    )
    func resetStartsANewHistory() async throws {
        let engine = EngineFake().engine()
        try await engine.prefill([12, 13, 14, 15, 16, 17])
        engine.reset()
        #expect(engine.tokens.isEmpty)
        #expect(!engine.hasLogits)
        let other: [Int32] = [21, 3, 8]
        try await engine.prefill(other)
        #expect(try Self.lastLogits(engine) == Self.expected(other).last?.logits)
    }

    @Test(
        "With the call shape rule of Gemma 4 31B, prefill of 112 tokens calls main with 96, 7, 7 and 2 tokens, and the prefill function with 96, 7, 7 and 1 before main reads the last token"
    )
    func callsFollowTheCallShapeRule() async throws {
        let rule = try #require(Engine.callShapeRules["google/gemma-4-31B-it"])
        let input = (0..<112).map { Int32($0 % 50 + 1) }
        let mainFake = EngineFake()
        let mainOnly = mainFake.engine(contextLimit: 256, chunk: 256, rule: rule)
        try await mainOnly.prefill(input, usePrefillFunction: false)
        #expect(mainFake.calls == [Self.main(96, 96), Self.main(7, 103), Self.main(7, 110), Self.main(2, 112)])
        #expect(try Self.lastLogits(mainOnly) == Self.expected(input).last?.logits)

        let fake = EngineFake()
        let engine = fake.engine(contextLimit: 256, chunk: 256, rule: rule)
        try await engine.prefill(input)
        #expect(
            fake.calls == [
                Self.prefill(96, 96), Self.prefill(7, 103), Self.prefill(7, 110), Self.prefill(1, 111),
                Self.main(1, 112),
            ])
        #expect(try Self.lastLogits(engine) == Self.expected(input).last?.logits)
    }

    @Test(
        "When the run throws before or after it writes, the tokens stay as they were before that call, and after a reset the engine reads as expected",
        arguments: [false, true])
    func failedRunKeepsTheTokens(afterWriting: Bool) async throws {
        let fake = EngineFake()
        let engine = fake.engine(prefillFunction: false)
        let input = (1...10).map { Int32($0 * 7) }
        fake.failure = (call: 1, afterWriting: afterWriting)
        await #expect(throws: EngineFakeError.requested) { try await engine.prefill(input) }
        #expect(engine.tokens == Array(input[0..<4]))
        #expect(fake.calls == [Self.main(4, 4), Self.main(4, 8)])
        fake.failure = (call: 2, afterWriting: afterWriting)
        await #expect(throws: EngineFakeError.requested) { try await engine.step(3) }
        #expect(engine.tokens == Array(input[0..<4]))
        fake.failure = (call: 3, afterWriting: afterWriting)
        await #expect(throws: EngineFakeError.requested) {
            try await engine.readInOneCall([1, 2], outputs: ["hidden"])
        }
        #expect(engine.tokens == Array(input[0..<4]))

        engine.reset()
        try await engine.prefill(input)
        #expect(engine.tokens == input)
        #expect(try Self.lastLogits(engine) == Self.expected(input).last?.logits)
    }

    @Test(
        "A read past the context limit is refused with contextOverflow before any call and leaves the engine as it was, and every read after unload is refused with unloaded"
    )
    func limitAndUnload() async throws {
        let fake = EngineFake()
        let engine = fake.engine(contextLimit: 8)
        let start: [Int32] = [1, 2, 3, 4, 5, 6]
        try await engine.prefill(start)
        try await engine.step(7)
        try await engine.step(8)
        let calls = fake.calls
        let overflow = EngineError.contextOverflow(needed: 9, limit: 8)
        await #expect(throws: overflow) { try await engine.prefill([9]) }
        await #expect(throws: overflow) { try await engine.step(9) }
        await #expect(throws: overflow) { try await engine.readInOneCall([9]) }
        #expect(fake.calls == calls)
        #expect(engine.tokens == start + [7, 8])
        #expect(try Self.lastLogits(engine) == Self.expected(start + [7, 8]).last?.logits)

        engine.unload()
        #expect(engine.tokens.isEmpty)
        #expect(!engine.hasLogits)
        await #expect(throws: EngineError.unloaded) { try await engine.prefill([1]) }
        await #expect(throws: EngineError.unloaded) { try await engine.step(1) }
        await #expect(throws: EngineError.unloaded) { try await engine.readInOneCall([1]) }
        #expect(fake.calls == calls)
    }

    @Test(
        "The initializer makes the load statistics once, as its last step after the first logits array, and later reads do not make them again"
    )
    func loadStatisticsAreMadeLast() async throws {
        let fake = EngineFake()
        let engine = fake.engine()
        #expect(fake.made == ["logits 1", "load statistics"])
        #expect(engine.loadStats.specializeSeconds == 1 && engine.loadStats.totalSeconds == 2)
        try await engine.prefill([1, 2, 3, 4, 5])
        try await engine.readInOneCall([6, 7])
        #expect(fake.made == ["logits 1", "load statistics", "logits 2"])
    }

    @Test(
        "Warming up a prepared copy reads one token with the prefill function when there is one and then with main, and leaves the engine reset with its statistics and preparation setting as before",
        arguments: [true, false])
    func warmUpLeavesTheEngineReset(hasPrefillFunction: Bool) async throws {
        let fake = EngineFake()
        let engine = fake.engine(prefillFunction: hasPrefillFunction)
        engine.measuresPreparation = true
        try await engine.warmUpPreparedCopy()
        #expect(fake.calls == (hasPrefillFunction ? [Self.prefill(1, 1)] : []) + [Self.main(1, 1)])
        #expect(engine.tokens.isEmpty)
        #expect(!engine.hasLogits)
        #expect(engine.measuresPreparation)
        #expect(engine.stats.prefillTokens == 0 && engine.stats.decodeTokens == 0)
        let next: [Int32] = [3, 3]
        try await engine.prefill(next)
        #expect(try Self.lastLogits(engine) == Self.expected(next).last?.logits)
    }
}
