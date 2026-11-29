import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct EngineProvisionalTests {
    typealias Row = (logits: [Float16], hidden: [Float16])
    typealias Outcome = (
        cancelled: Bool, tokens: [Int32], logits: [Float16]?, hidden: [Float16]?, rows: Bool, calls: Int,
        next: [Float16]?
    )

    private static func expected(_ history: [Int32]) -> [Row] {
        var rows: [Row] = []
        var sum = 0
        var positionTrail = 0
        for (position, token) in history.map({ Int($0) }).enumerated() {
            sum += 13 * token + 8
            positionTrail = (3 * positionTrail + position + 1) % 509
            let total = sum
            let trail = positionTrail
            rows.append(
                (
                    logits: (0..<7).map { Float16((total + 17 * trail + 23 * $0) % 1009) },
                    hidden: (0..<4).map { Float16((2 * total + 31 * trail + 29 * $0 + 1) % 1013) }
                ))
        }
        return rows
    }

    private static func keyValueRange(_ history: [Int32]) -> [Int] {
        let tokens = history.map { Int($0) }
        let keys = (0..<2).flatMap { head in tokens.flatMap { token in (0..<3).map { 3 * token + 5 * head + $0 } } }
        return keys + tokens.flatMap { token in (0..<2).map { 7 * token + $0 } }
    }

    private static func top(_ values: [Float16]) -> Int32 {
        Int32(values.indices.reduce(0) { values[$1] > values[$0] ? $1 : $0 })
    }

    private static func main(_ count: Int, _ end: Int) -> EngineCall {
        EngineCall(usesPrefillFunction: false, tokenCount: count, end: end, writesLogits: true)
    }

    private static func lastLogits(_ engine: Engine) throws -> [Float16] {
        try #require(engine.hasLogits)
        return engine.logits()
    }

    private static func engine(
        _ fake: EngineFake, contextLimit: Int = 64, capacity: Int = 4, chunk: Int = 4,
        rule: Engine.CallShapeRule? = nil, prefillFunction: Bool = false
    ) -> Engine {
        fake.engine(
            contextLimit: contextLimit, capacity: capacity, chunk: chunk, rule: rule,
            prefillFunction: prefillFunction, fixedState: false)
    }

    @Test(
        "After a provisional read, every row gives the logits, the top token and the requested output of reading the provisional tokens one after another, and rows outside the read, names that were not requested and rows after keep or discard are errors"
    )
    func rowsFollowTheHistory() async throws {
        let engine = Self.engine(EngineFake())
        let prefix: [Int32] = [5, 9, 2]
        let read: [Int32] = [7, 3, 8, 1, 6]
        let rows = Self.expected(prefix + read)
        try await engine.prefill(prefix)
        try await engine.readProvisionally(read, outputs: ["hidden"])
        #expect(engine.tokens == prefix + read)
        #expect(!engine.hasLogits)
        for row in 0..<5 {
            #expect(try engine.provisionalLogits(row: row) == rows[3 + row].logits)
            #expect(try engine.provisionalToken(row: row) == Self.top(rows[3 + row].logits))
            #expect(try engine.provisionalOutput("hidden", row: row) == rows[3 + row].hidden)
        }
        #expect(throws: ProvisionalReadError.rowOutOfRange(row: 5, rows: 5)) { try engine.provisionalLogits(row: 5) }
        #expect(throws: ProvisionalReadError.rowOutOfRange(row: -1, rows: 5)) { try engine.provisionalToken(row: -1) }
        #expect(throws: ProvisionalReadError.rowOutOfRange(row: 5, rows: 5)) {
            try engine.provisionalOutput("hidden", row: 5)
        }
        #expect(throws: ProvisionalReadError.notRead("tap")) { try engine.provisionalOutput("tap", row: 0) }
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        try engine.keep(2)
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.provisionalLogits(row: 0) }
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.provisionalToken(row: 0) }
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.provisionalOutput("hidden", row: 0) }
        try await engine.readProvisionally([4, 4])
        try engine.discard()
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.provisionalLogits(row: 0) }
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.keep(1) }
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.discard() }
    }

    @Test(
        "Keeping all, some or one of the provisional tokens leaves the tokens, the logits and the output row of the kept tokens without changing the statistics, and reading on matches reading the kept tokens from the start",
        arguments: [8, 4, 1])
    func keepLeavesTheKeptTokens(count: Int) async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake, chunk: 8)
        let prefix: [Int32] = [11, 4, 9]
        let read: [Int32] = [2, 7, 1, 8, 2, 8, 1, 8]
        try await engine.prefill(prefix)
        let stats = engine.stats
        try await engine.readProvisionally(read, outputs: ["hidden"])
        try engine.keep(count)
        var history = prefix + read.prefix(count)
        let kept = try #require(Self.expected(history).last)
        #expect(engine.tokens == history)
        #expect(try Self.lastLogits(engine) == kept.logits)
        #expect(try engine.output("hidden", row: 0) == kept.hidden)
        #expect(throws: OutputRowError.rowOutOfRange(row: 1, rows: 1)) { try engine.output("hidden", row: 1) }
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(engine.stats.prefillTokens == stats.prefillTokens && engine.stats.decodeTokens == stats.decodeTokens)
        #expect(
            engine.stats.prefillSeconds == stats.prefillSeconds && engine.stats.decodeSeconds == stats.decodeSeconds)
        try await engine.step(13)
        #expect(fake.keyValueRanges.last == Self.keyValueRange(history))
        history.append(13)
        #expect(try Self.lastLogits(engine) == Self.expected(history).last?.logits)
        try await engine.readInOneCall([6, 5], outputs: ["hidden"])
        history += [6, 5]
        #expect(try engine.output("hidden", row: 1) == Self.expected(history).last?.hidden)
        try await engine.readProvisionally([3, 3, 9])
        try engine.keep(2)
        history += [3, 3]
        #expect(engine.tokens == history)
        #expect(try Self.lastLogits(engine) == Self.expected(history).last?.logits)
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
    }

    @Test(
        "Two runs that keep the same tokens and differ only in the discarded tail read on to the same logits, outputs, tokens and capacity, also when the rows of the states past the positions hold sentinel values"
    )
    func discardedTailDoesNotChangeWhatFollows() async throws {
        func run(tail: [Int32], sentinel: Bool) async throws -> (
            rows: [[Float16]], tokens: [Int32], capacity: Int, ranges: [[Int]]
        ) {
            let fake = EngineFake()
            let engine = Self.engine(fake, chunk: 8)
            try await engine.prefill([3, 1, 4])
            try await engine.readProvisionally([1, 5] + tail, outputs: ["hidden"])
            try engine.keep(2)
            fake.sentinelBeyondEnd = sentinel
            var rows = [try Self.lastLogits(engine), try engine.output("hidden", row: 0)]
            for token: Int32 in [9, 2, 6] {
                try await engine.step(token)
                rows.append(try Self.lastLogits(engine))
            }
            try await engine.readInOneCall([5, 3], outputs: ["hidden"])
            rows += [try engine.logits(row: 0), try engine.logits(row: 1), try engine.output("hidden", row: 1)]
            return (rows, engine.tokens, engine.kvCapacity, Array(fake.keyValueRanges.suffix(4)))
        }
        let first = try await run(tail: [9, 2, 6, 5, 3, 5], sentinel: false)
        let second = try await run(tail: [8, 8, 8, 1, 1, 1], sentinel: true)
        #expect(first.rows == second.rows)
        #expect(first.tokens == second.tokens && first.capacity == second.capacity)
        #expect(first.ranges == second.ranges)
        let history: [Int32] = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3]
        let rows = Self.expected(history)
        #expect(first.tokens == history)
        #expect(first.ranges == [5, 6, 7, 8].map { Self.keyValueRange(Array(history[..<$0])) })
        #expect(
            first.rows == [
                rows[4].logits, rows[4].hidden, rows[5].logits, rows[6].logits, rows[7].logits, rows[8].logits,
                rows[9].logits, rows[9].hidden,
            ])
    }

    @Test(
        "Discarding a provisional read brings back the tokens, the logits, whether there are logits and the outputs from before it, also when there were no logits, and reading on matches the tokens without the provisional ones"
    )
    func discardBringsBackTheEarlierState() async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake)
        try await engine.readProvisionally([4, 4, 1])
        try engine.discard()
        #expect(engine.tokens.isEmpty)
        #expect(!engine.hasLogits)
        let prefix: [Int32] = [2, 7, 1, 8]
        try await engine.readInOneCall(prefix, outputs: ["hidden"])
        let logits = try Self.lastLogits(engine)
        let hidden = try engine.output("hidden", row: 3)
        try await engine.readProvisionally([9, 9, 9, 9, 9, 9, 9, 9], outputs: ["hidden"])
        try engine.discard()
        #expect(engine.tokens == prefix)
        #expect(try Self.lastLogits(engine) == logits)
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(try engine.output("hidden", row: 3) == hidden)
        #expect(logits == Self.expected(prefix).last?.logits)
        try await engine.step(5)
        #expect(fake.keyValueRanges.last == Self.keyValueRange(prefix))
        #expect(try Self.lastLogits(engine) == Self.expected(prefix + [5]).last?.logits)
    }

    @Test(
        "A provisional read split by the chunk size or by the call shape rule reads every call with main and puts the rows of every call in order"
    )
    func splitReadsKeepTheRowsInOrder() async throws {
        let read: [Int32] = [6, 1, 3, 9, 4, 2, 7, 5]
        let chunked = EngineFake()
        let engine = Self.engine(chunked)
        try await engine.prefill([8, 3, 5])
        try await engine.readProvisionally(read, outputs: ["hidden"])
        #expect(chunked.calls == [Self.main(3, 3), Self.main(4, 7), Self.main(4, 11)])
        #expect(chunked.keyValueRanges.last == Self.keyValueRange([8, 3, 5] + read.prefix(4)))
        let rows = Self.expected([8, 3, 5] + read)
        #expect(try (0..<8).map { try engine.provisionalLogits(row: $0) } == rows[3..<11].map { $0.logits })
        #expect(try (0..<8).map { try engine.provisionalOutput("hidden", row: $0) } == rows[3..<11].map { $0.hidden })

        let rule = try #require(Engine.callShapeRules["google/gemma-4-31B-it"])
        let ruled = EngineFake()
        let other = Self.engine(ruled, contextLimit: 256, chunk: 256, rule: rule, prefillFunction: true)
        let prefix = (0..<100).map { Int32($0 % 40 + 1) }
        try await other.prefill(prefix)
        try await other.readProvisionally(read)
        #expect(ruled.calls.suffix(2) == [Self.main(7, 107), Self.main(1, 108)])
        #expect(ruled.keyValueRanges.last == Self.keyValueRange(prefix + read.prefix(7)))
        let ruledRows = Self.expected(prefix + read)
        #expect(try (0..<8).map { try other.provisionalLogits(row: $0) } == ruledRows[100..<108].map { $0.logits })
        try other.keep(8)
        #expect(try Self.lastLogits(other) == ruledRows[107].logits)
    }

    @Test(
        "A provisional read that grows the state capacity twice reads on as expected after keep and after discard",
        arguments: [true, false])
    func provisionalReadsAcrossCapacityGrowth(keeps: Bool) async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake, capacity: 4)
        var history: [Int32] = [2, 4, 6]
        try await engine.prefill(history)
        let read: [Int32] = [1, 3, 5, 7, 9, 2, 4, 6]
        try await engine.readProvisionally(read)
        #expect(engine.kvCapacity == 16)
        if keeps {
            try engine.keep(5)
            history += read.prefix(5)
        } else {
            try engine.discard()
        }
        for token: Int32 in [8, 1] {
            try await engine.step(token)
            #expect(fake.keyValueRanges.last == Self.keyValueRange(history))
            history.append(token)
            #expect(try Self.lastLogits(engine) == Self.expected(history).last?.logits)
        }
        #expect(engine.tokens == history)
    }

    @Test(
        "During a provisional read, prefill, step, reading in one call, restore and another provisional read are refused without changing the engine, and keep works afterwards"
    )
    func operationsAreRefusedDuringAProvisionalRead() async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake)
        try await engine.prefill([3, 3])
        let point = engine.checkpoint()
        try await engine.readProvisionally([5, 1, 2], outputs: ["hidden"])
        let calls = fake.calls
        let refused = ProvisionalReadError.inProgress
        await #expect(throws: refused) { try await engine.prefill([1]) }
        await #expect(throws: refused) { try await engine.prefill([1], usePrefillFunction: false) }
        await #expect(throws: refused) { try await engine.step(1) }
        await #expect(throws: refused) { try await engine.readInOneCall([1]) }
        await #expect(throws: refused) { try await engine.readProvisionally([1]) }
        await #expect(throws: refused) { _ = try await engine.generate([1], maxTokens: 2, stopTokens: []) }
        #expect(throws: refused) { try engine.restore(point) }
        #expect(fake.calls == calls)
        #expect(engine.tokens == [3, 3, 5, 1, 2])
        #expect(!engine.hasLogits)
        let rows = Self.expected([3, 3, 5, 1, 2])
        #expect(try engine.provisionalOutput("hidden", row: 2) == rows[4].hidden)
        try engine.keep(3)
        #expect(try Self.lastLogits(engine) == rows[4].logits)
    }

    @Test(
        "When the second call of a provisional read throws, before or after it writes or with a cancellation error, the engine refuses everything but reset and unload until a reset, and reads as expected after it",
        arguments: [(false, false), (true, false), (false, true)] as [(Bool, Bool)])
    func failedCallNeedsAReset(afterWriting: Bool, cancellation: Bool) async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake)
        try await engine.prefill([4, 2, 9])
        let point = engine.checkpoint()
        fake.failure = (call: 2, afterWriting: afterWriting)
        if cancellation { fake.failureError = CancellationError() }
        do {
            try await engine.readProvisionally([1, 2, 3, 4, 5, 6, 7, 8], outputs: ["hidden"])
            Issue.record("The provisional read did not throw")
        } catch {
            #expect(cancellation ? error is CancellationError : (error as? EngineFakeError) == .requested)
        }
        let reset = ProvisionalReadError.needsReset
        await #expect(throws: reset) { try await engine.prefill([1]) }
        await #expect(throws: reset) { try await engine.step(1) }
        await #expect(throws: reset) { try await engine.readInOneCall([1]) }
        await #expect(throws: reset) { try await engine.readProvisionally([1]) }
        #expect(throws: reset) { try engine.restore(point) }
        #expect(throws: reset) { try engine.keep(1) }
        #expect(throws: reset) { try engine.discard() }
        #expect(throws: reset) { try engine.provisionalLogits(row: 0) }
        #expect(throws: reset) { try engine.provisionalToken(row: 0) }
        #expect(throws: reset) { try engine.provisionalOutput("hidden", row: 0) }
        #expect(!engine.hasLogits)
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(throws: OutputRowError.notRead("hidden")) { try engine.output("hidden", row: 0) }
        #expect(fake.calls.count == 3)
        engine.reset()
        try await engine.prefill([6, 6, 2])
        #expect(try Self.lastLogits(engine) == Self.expected([6, 6, 2]).last?.logits)
    }

    @Test(
        "When the task is cancelled during a call that succeeds, the provisional read is discarded with a cancellation error and the engine reads on as expected",
        arguments: [1, 2])
    func cancellationAfterACallDiscardsTheRead(cancelledCall: Int) async throws {
        let outcome = try await Task { () async throws -> Outcome in
            let fake = EngineFake()
            let engine = Self.engine(fake)
            try await engine.readInOneCall([2, 7, 1], outputs: ["hidden"])
            fake.cancelsAt = cancelledCall
            var cancelled = false
            do {
                try await engine.readProvisionally([5, 5, 5, 5, 6, 6, 6, 6], outputs: ["hidden"])
            } catch {
                cancelled = error is CancellationError
            }
            let tokens = engine.tokens
            let logits = engine.hasLogits ? engine.logits() : nil
            let hidden = try? engine.output("hidden", row: 2)
            let rows = (try? engine.logits(row: 0)) != nil
            let calls = fake.calls.count
            try await engine.step(4)
            return (cancelled, tokens, logits, hidden, rows, calls, engine.hasLogits ? engine.logits() : nil)
        }.value
        let rows = Self.expected([2, 7, 1])
        #expect(outcome.cancelled)
        #expect(outcome.tokens == [2, 7, 1])
        #expect(outcome.logits == rows[2].logits)
        #expect(outcome.hidden == rows[2].hidden)
        #expect(!outcome.rows)
        #expect(outcome.calls == 1 + cancelledCall)
        #expect(outcome.next == Self.expected([2, 7, 1, 4]).last?.logits)
    }

    @Test(
        "A provisional read of no tokens, past the context limit, of an output that main does not have or of the logits, on an engine with a fixed state or after unload is refused before any call without changing the engine"
    )
    func readsAreRefusedBeforeTheyStart() async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake, contextLimit: 8)
        try await engine.prefill([1, 2, 3, 4, 5])
        let calls = fake.calls
        let logits = try Self.lastLogits(engine)
        await #expect(throws: ProvisionalReadError.noTokens) { try await engine.readProvisionally([]) }
        await #expect(throws: EngineError.contextOverflow(needed: 9, limit: 8)) {
            try await engine.readProvisionally([6, 7, 8, 9])
        }
        await #expect(throws: OutputRowError.unreadableOutput("missing")) {
            try await engine.readProvisionally([6], outputs: ["hidden", "missing"])
        }
        await #expect(throws: OutputRowError.unreadableOutput("logits")) {
            try await engine.readProvisionally([6], outputs: ["logits"])
        }
        #expect(fake.calls == calls)
        #expect(engine.tokens == [1, 2, 3, 4, 5])
        #expect(try Self.lastLogits(engine) == logits)
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.keep(1) }

        let hybridFake = EngineFake()
        let hybrid = hybridFake.engine()
        try await hybrid.prefill([1, 2])
        let hybridCalls = hybridFake.calls
        await #expect(throws: ProvisionalReadError.fixedState) { try await hybrid.readProvisionally([3]) }
        #expect(hybridFake.calls == hybridCalls)
        #expect(hybrid.tokens == [1, 2])

        engine.unload()
        await #expect(throws: EngineError.unloaded) { try await engine.readProvisionally([1]) }
    }

    @Test("Keeping no token or more tokens than were read is refused and leaves the provisional read in place")
    func keepOutsideTheReadIsRefused() async throws {
        let engine = Self.engine(EngineFake())
        let tokens: [Int32] = [7, 7, 4, 5, 6]
        let rows = Self.expected(tokens)
        try await engine.prefill([7, 7])
        try await engine.readProvisionally([4, 5, 6])
        #expect(throws: ProvisionalReadError.countOutOfRange(count: 0, read: 3)) { try engine.keep(0) }
        #expect(throws: ProvisionalReadError.countOutOfRange(count: 4, read: 3)) { try engine.keep(4) }
        #expect(engine.tokens == tokens)
        #expect(try engine.provisionalLogits(row: 2) == rows[4].logits)
        try engine.keep(3)
        #expect(try Self.lastLogits(engine) == rows[4].logits)
        try await engine.readProvisionally([1, 1])
        #expect(throws: ProvisionalReadError.countOutOfRange(count: 3, read: 2)) { try engine.keep(3) }
        try engine.discard()
        #expect(engine.tokens == tokens)
        #expect(try Self.lastLogits(engine) == rows[4].logits)
    }

    @Test(
        "Reset brings the engine back from a provisional read and from a failed one, and after unload from either a provisional read is refused as unloaded"
    )
    func resetAndUnloadEndTheProvisionalStates() async throws {
        let fake = EngineFake()
        let engine = Self.engine(fake)
        try await engine.prefill([5, 5])
        try await engine.readProvisionally([1, 2, 3])
        engine.reset()
        #expect(engine.tokens.isEmpty)
        try await engine.readInOneCall([9, 8])
        #expect(try Self.lastLogits(engine) == Self.expected([9, 8]).last?.logits)
        fake.failure = (call: fake.calls.count, afterWriting: true)
        await #expect(throws: EngineFakeError.requested) { try await engine.readProvisionally([3]) }
        engine.reset()
        try await engine.readProvisionally([6, 4])
        try engine.keep(1)
        #expect(try Self.lastLogits(engine) == Self.expected([6]).last?.logits)
        try await engine.readProvisionally([2])
        engine.unload()
        #expect(engine.tokens.isEmpty)
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.keep(1) }
        await #expect(throws: EngineError.unloaded) { try await engine.readProvisionally([1]) }
        await #expect(throws: EngineError.unloaded) { try await engine.step(1) }

        let failedFake = EngineFake()
        let failed = Self.engine(failedFake)
        failedFake.failure = (call: 0, afterWriting: false)
        await #expect(throws: EngineFakeError.requested) { try await failed.readProvisionally([3]) }
        failed.unload()
        #expect(throws: ProvisionalReadError.notInProgress) { try failed.discard() }
        await #expect(throws: EngineError.unloaded) { try await failed.readProvisionally([1]) }
    }

    @Test(
        "A provisional read whose logits rows cannot be read is refused after its call and leaves the engine as it was before the read"
    )
    func unreadableRowsDiscardTheRead() async throws {
        let engine = EngineFake().engine(
            prefillFunction: false, fixedState: false, layout: (rowPadding: 0, elementStride: 2))
        try await engine.readInOneCall([1, 2])
        await #expect(throws: LogitRowError.nonContiguousRows) { try await engine.readProvisionally([3, 4]) }
        #expect(engine.tokens == [1, 2])
        #expect(engine.hasLogits)
        #expect(throws: LogitRowError.noLogits) { try engine.logits(row: 0) }
        #expect(throws: ProvisionalReadError.notInProgress) { try engine.keep(1) }
    }
}
