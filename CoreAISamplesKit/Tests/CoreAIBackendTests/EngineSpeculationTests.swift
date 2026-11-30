import CoreAI
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct EngineSpeculationTests {
    struct Condition: Sendable, CustomTestStringConvertible {
        var name: String
        var input: [Int32] = [5, 9, 2, 3, 1]
        var maxTokens = 24
        var stopTokens: Set<Int32> = []
        var maxDrafts = 3
        var contextLimit = 64
        var chunk = 4
        var rule: Engine.CallShapeRule?

        var testDescription: String { name }
    }

    enum Drafter: Sendable, Equatable, CustomTestStringConvertible {
        case correct, wrong
        case wrongFrom(Int)
        case random(UInt64)
        case fewer, more, none, negative, beyondVocabulary

        var testDescription: String { String(describing: self) }
    }

    struct Run: Sendable, Equatable {
        var notified: [Int32] = []
        var output: [Int32]?
        var error: String?
        var history: [Int32] = []
        var logits: [UInt16]?
    }

    struct Outcome: Sendable {
        var cancelled = false
        var notified: [Int32] = []
        var history: [Int32] = []
        var calls = 0
        var logits: [UInt16]?
        var next: [UInt16]?
    }

    struct DraftFailure: Error, Equatable {}

    struct StopCase: Sendable, CustomTestStringConvertible {
        let maxDrafts: Int
        let stop: Int32
        let index: Int
        let rounds: Int

        var testDescription: String { "stop on \(stop) with \(maxDrafts) drafts" }
    }

    final class DraftScript {
        let drafter: Drafter
        let reference: [Int32]
        let inputCount: Int
        var generator: SplitMix64
        var requests: [DraftRequest] = []

        init(_ drafter: Drafter, reference: [Int32], inputCount: Int) {
            self.drafter = drafter
            self.reference = reference
            self.inputCount = inputCount
            if case .random(let seed) = drafter {
                generator = SplitMix64(state: seed)
            } else {
                generator = SplitMix64(state: 0)
            }
        }

        func draft(_ request: DraftRequest) -> [Int32] {
            requests.append(request)
            let start = request.position - inputCount + 1
            let correct = (start..<(start + request.count + 2)).map { $0 < reference.count ? reference[$0] : 0 }
            let wrong = correct.map { ($0 + 1) % 7 }
            switch drafter {
            case .correct: return Array(correct.prefix(request.count))
            case .wrong: return Array(wrong.prefix(request.count))
            case .wrongFrom(let index): return (0..<request.count).map { $0 < index ? correct[$0] : wrong[$0] }
            case .random: return (0..<request.count).map { _ in Int32(generator.next() % 7) }
            case .fewer: return Array(correct.prefix(request.count - 1))
            case .more: return correct
            case .none: return []
            case .negative, .beyondVocabulary:
                var drafts = Array(correct.prefix(request.count))
                drafts[min(1, drafts.count - 1)] = drafter == .negative ? -1 : 7
                return drafts
            }
        }
    }

    static let drafters: [Drafter] =
        [.correct, .wrong] + (0...7).map { Drafter.wrongFrom($0) }
        + [.random(11), .random(29), .fewer, .more, .none, .negative, .beyondVocabulary]

    static let conditions: [Condition] =
        [
            Condition(name: "one draft", maxDrafts: 1),
            Condition(name: "three drafts"),
            Condition(name: "seven drafts", maxDrafts: 7),
            Condition(name: "one token", maxTokens: 1, maxDrafts: 7),
            Condition(name: "two tokens", maxTokens: 2, maxDrafts: 7),
            Condition(name: "six tokens", maxTokens: 6, maxDrafts: 7),
            Condition(name: "eleven tokens", maxTokens: 11),
            Condition(name: "stop on the first token", stopTokens: [6]),
            Condition(name: "stop on token 1", stopTokens: [1]),
            Condition(name: "stop on token 0", stopTokens: [0]),
            Condition(name: "stop on token 4", stopTokens: [4], maxDrafts: 1),
        ]
        + (0...8).map { Condition(name: "room \($0)", maxDrafts: 7, contextLimit: 5 + $0) }
        + [
            Condition(name: "long input", input: [5, 9, 2, 3, 1, 8, 0, 6, 2], maxDrafts: 7),
            Condition(name: "one input token", input: [4]),
            Condition(
                name: "split calls", maxDrafts: 7, chunk: 8, rule: (avoidedEnds: 9...13, shortestAffectedLength: 2)),
        ]

    private static func rows(_ history: [Int32]) -> [(logits: [Float16], hidden: [Float16])] {
        var rows: [(logits: [Float16], hidden: [Float16])] = []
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

    private static func top(_ values: [Float16]) -> Int32 {
        Int32(values.indices.reduce(0) { values[$1] > values[$0] ? $1 : $0 })
    }

    private static func greedy(_ condition: Condition) -> (notified: [Int32], overflows: Bool) {
        var history = condition.input
        var notified: [Int32] = []
        while true {
            let token = top(rows(history)[history.count - 1].logits)
            notified.append(token)
            if notified.count >= condition.maxTokens || condition.stopTokens.contains(token) {
                return (notified, false)
            }
            if history.count >= condition.contextLimit { return (notified, true) }
            history.append(token)
        }
    }

    private static func bits(_ values: [Float16]) -> [UInt16] {
        values.map(\.bitPattern)
    }

    private static func lastLogits(_ engine: Engine) throws -> [UInt16] {
        try #require(engine.hasLogits)
        return bits(engine.logits())
    }

    private static func main(_ count: Int, _ end: Int) -> EngineCall {
        EngineCall(usesPrefillFunction: false, tokenCount: count, end: end, writesLogits: true)
    }

    private static func engine(_ fake: EngineFake, _ condition: Condition) -> Engine {
        fake.engine(
            contextLimit: condition.contextLimit, chunk: condition.chunk, rule: condition.rule, fixedState: false)
    }

    private static func finish(_ run: inout Run, _ engine: Engine) {
        run.history = engine.tokens
        run.logits = engine.hasLogits ? bits(engine.logits()) : nil
    }

    private static func sequential(_ condition: Condition) async -> Run {
        let engine = Self.engine(EngineFake(), condition)
        var notified: [Int32] = []
        var run = Run()
        do {
            run.output = try await engine.generate(
                condition.input, maxTokens: condition.maxTokens, stopTokens: condition.stopTokens,
                onToken: { notified.append($0) })
        } catch {
            run.error = String(describing: error)
        }
        run.notified = notified
        finish(&run, engine)
        return run
    }

    private static func speculative(_ condition: Condition, script: DraftScript) async -> Run {
        let engine = Self.engine(EngineFake(), condition)
        var notified: [Int32] = []
        var run = Run()
        do {
            let result = try await engine.generateSpeculatively(
                condition.input, maxTokens: condition.maxTokens, stopTokens: condition.stopTokens,
                hiddenOutput: "hidden", maxDrafts: condition.maxDrafts, drafter: { script.draft($0) },
                onToken: { notified.append($0) })
            run.output = result.tokens
        } catch {
            run.error = String(describing: error)
        }
        run.notified = notified
        finish(&run, engine)
        return run
    }

    private static func sequences(_ length: Int) -> [[Int32]] {
        (0..<length).reduce([[]]) { partial, _ in partial.flatMap { prefix in (0..<3).map { prefix + [Int32($0)] } } }
    }

    @Test(
        "The accepted count is the number of leading drafts that equal the top tokens of their rows, for every pair of draft and top token lists of up to three tokens out of three"
    )
    func acceptedDraftsCountTheLeadingMatches() {
        var pairs = 0
        for length in 0...3 {
            let lists = Self.sequences(length)
            for drafts in lists {
                for tops in lists {
                    var expected = 0
                    while expected < length && drafts[expected] == tops[expected] { expected += 1 }
                    #expect(Engine.acceptedDrafts(drafts, tops: tops) == expected)
                    pairs += 1
                }
            }
        }
        #expect(pairs == 1 + 9 + 81 + 729)
    }

    @Test(
        "For every drafter and condition, the speculative loop gives the tokens, the notifications, the final tokens, the logits and the error of the sequential generation, and the tokens that the history gives without buffers",
        arguments: drafters, conditions)
    func matchesTheSequentialGeneration(drafter: Drafter, condition: Condition) async throws {
        let sequential = await Self.sequential(condition)
        let expected = Self.greedy(condition)
        #expect(sequential.notified == expected.notified)
        #expect((sequential.error != nil) == expected.overflows)
        let script = DraftScript(drafter, reference: sequential.notified, inputCount: condition.input.count)
        let speculative = await Self.speculative(condition, script: script)
        #expect(speculative == sequential)
        #expect(speculative.notified == expected.notified)
        if !expected.overflows { #expect(speculative.output == expected.notified) }
    }

    @Test(
        "In a fixed scenario, the loop reads only with main, sends the drafter the anchor, its position, the number of drafts and the hidden states of the last kept position, notifies drafts after keeping them and records the rounds, the drafts read and the accepted drafts"
    )
    func fixedScenarioCallsRequestsAndRecord() async throws {
        let fake = EngineFake()
        let engine = fake.engine(fixedState: false)
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        let rows = Self.rows(input + reference)
        let wrong = (reference[6] + 1) % 7
        let scripts: [[Int32]] = [
            [reference[1], reference[2], reference[3]],
            [reference[5], wrong, reference[7]],
            [-1, reference[8], reference[9]],
            [reference[8], 7, reference[10]],
            [reference[10], reference[11], reference[12]],
        ]
        var requests: [[Int]] = []
        var notified: [[Int]] = []
        let result = try await engine.generateSpeculatively(
            input, maxTokens: 11, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
            drafter: { request in
                requests.append(
                    [Int(request.anchor), request.position, request.count]
                        + request.hiddenStates.map { Int($0.bitPattern) })
                return scripts[requests.count - 1]
            },
            onToken: { notified.append([Int($0), engine.tokens.count]) })
        let request = { (anchor: Int, position: Int, count: Int) -> [Int] in
            [Int(reference[anchor]), position, count] + rows[position - 1].hidden.map { Int($0.bitPattern) }
        }
        #expect(
            fake.calls == [
                Self.main(4, 4), Self.main(1, 5), Self.main(4, 9), Self.main(4, 13), Self.main(1, 12),
                Self.main(2, 14), Self.main(2, 16),
            ])
        #expect(
            requests == [request(0, 5, 3), request(4, 9, 3), request(6, 11, 3), request(7, 12, 3), request(9, 14, 1)])
        let reads = [5, 9, 9, 9, 9, 11, 11, 12, 14, 14, 15]
        #expect(notified == zip(reference, reads).map { [Int($0), $1] })
        #expect(result.tokens == Array(reference.prefix(11)))
        #expect(engine.tokens == input + reference.prefix(10))
        #expect(try Self.lastLogits(engine) == Self.bits(rows[14].logits))
        #expect(result.rounds == 5)
        #expect(result.draftedTokens == 8)
        #expect(result.acceptedTokens == 6)
        #expect(result.drafterTime >= .zero)
        #expect(result.verificationTime >= .zero)
    }

    @Test(
        "A stop token ends the loop without a verification read when it is an anchor, and keeps only the tokens before it when it is an accepted draft",
        arguments: [
            StopCase(maxDrafts: 1, stop: 4, index: 18, rounds: 9), StopCase(maxDrafts: 3, stop: 0, index: 9, rounds: 3),
        ])
    func stopTokensEndTheLoop(_ stopCase: StopCase) async throws {
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        try #require(reference.firstIndex(of: stopCase.stop) == stopCase.index)
        let engine = EngineFake().engine(fixedState: false)
        let script = DraftScript(.correct, reference: reference, inputCount: input.count)
        let result = try await engine.generateSpeculatively(
            input, maxTokens: 24, stopTokens: [stopCase.stop], hiddenOutput: "hidden", maxDrafts: stopCase.maxDrafts,
            drafter: { script.draft($0) })
        #expect(result.tokens == Array(reference.prefix(stopCase.index + 1)))
        #expect(engine.tokens == input + reference.prefix(stopCase.index))
        #expect(result.rounds == stopCase.rounds)
        #expect(result.draftedTokens == 9)
        #expect(result.acceptedTokens == 9)
    }

    @Test(
        "When the drafter throws, the loop throws its error after notifying a prefix of the sequential tokens, and the engine stays at the start of the round and reads on"
    )
    func drafterFailureLeavesTheRoundStart() async throws {
        let fake = EngineFake()
        let engine = fake.engine(fixedState: false)
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        let rows = Self.rows(input + reference)
        var notified: [Int32] = []
        var requests = 0
        var thrown: (any Error)?
        do {
            _ = try await engine.generateSpeculatively(
                input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
                drafter: { _ in
                    requests += 1
                    guard requests == 1 else { throw DraftFailure() }
                    return Array(reference[1...3])
                },
                onToken: { notified.append($0) })
        } catch {
            thrown = error
        }
        #expect(thrown as? DraftFailure == DraftFailure())
        #expect(notified == Array(reference.prefix(5)))
        #expect(engine.tokens == input + reference.prefix(4))
        #expect(fake.calls.count == 3)
        #expect(try Self.lastLogits(engine) == Self.bits(rows[8].logits))
        try await engine.step(reference[4])
        #expect(try Self.lastLogits(engine) == Self.bits(rows[9].logits))
    }

    @Test(
        "When the task is cancelled in the drafter, the loop throws a cancellation error before reading the drafts, and the engine stays at the start of the round and reads on"
    )
    func cancellationInTheDrafterReadsNothing() async throws {
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        let outcome = try await Task { () async throws -> Outcome in
            let fake = EngineFake()
            let engine = fake.engine(fixedState: false)
            let script = DraftScript(.correct, reference: reference, inputCount: input.count)
            var outcome = Outcome()
            do {
                _ = try await engine.generateSpeculatively(
                    input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
                    drafter: { request in
                        if script.requests.count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                        return script.draft(request)
                    },
                    onToken: { outcome.notified.append($0) })
            } catch {
                outcome.cancelled = error is CancellationError
            }
            outcome.history = engine.tokens
            outcome.calls = fake.calls.count
            outcome.logits = try Self.lastLogits(engine)
            try await engine.step(reference[4])
            outcome.next = try Self.lastLogits(engine)
            return outcome
        }.value
        let rows = Self.rows(input + reference)
        #expect(outcome.cancelled)
        #expect(outcome.notified == Array(reference.prefix(5)))
        #expect(outcome.history == input + reference.prefix(4))
        #expect(outcome.calls == 3)
        #expect(outcome.logits == Self.bits(rows[8].logits))
        #expect(outcome.next == Self.bits(rows[9].logits))
    }

    @Test(
        "When a verification read fails, the loop throws its error after notifying a prefix of the sequential tokens, the engine needs a reset, and after the reset the loop gives the sequential tokens",
        arguments: [false, true])
    func verificationFailureNeedsAReset(afterWriting: Bool) async throws {
        let fake = EngineFake()
        fake.failure = (call: 3, afterWriting: afterWriting)
        let engine = fake.engine(fixedState: false)
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        let script = DraftScript(.correct, reference: reference, inputCount: input.count)
        var notified: [Int32] = []
        var thrown: (any Error)?
        do {
            _ = try await engine.generateSpeculatively(
                input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
                drafter: { script.draft($0) },
                onToken: { notified.append($0) })
        } catch {
            thrown = error
        }
        #expect(thrown as? EngineFakeError == .requested)
        #expect(notified == Array(reference.prefix(5)))
        await #expect(throws: ProvisionalReadError.needsReset) { try await engine.step(reference[4]) }
        engine.reset()
        fake.failure = nil
        let again = try await engine.generateSpeculatively(
            input, maxTokens: 12, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
            drafter: { script.draft($0) })
        #expect(again.tokens == Array(reference.prefix(12)))
        #expect(engine.tokens == input + reference.prefix(11))
    }

    @Test(
        "When the task is cancelled after a verification read succeeded, the loop discards the read and throws a cancellation error, and the engine stays at the start of the round and reads on"
    )
    func cancellationAfterAVerificationReadDiscardsIt() async throws {
        let input: [Int32] = [5, 9, 2, 3, 1]
        let reference = Self.greedy(Condition(name: "reference", maxTokens: 30)).notified
        let outcome = try await Task { () async throws -> Outcome in
            let fake = EngineFake()
            fake.cancelsAt = 3
            let engine = fake.engine(fixedState: false)
            let script = DraftScript(.correct, reference: reference, inputCount: input.count)
            var outcome = Outcome()
            do {
                _ = try await engine.generateSpeculatively(
                    input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
                    drafter: { script.draft($0) },
                    onToken: { outcome.notified.append($0) })
            } catch {
                outcome.cancelled = error is CancellationError
            }
            outcome.history = engine.tokens
            outcome.calls = fake.calls.count
            outcome.logits = try Self.lastLogits(engine)
            try await engine.step(reference[4])
            outcome.next = try Self.lastLogits(engine)
            return outcome
        }.value
        let rows = Self.rows(input + reference)
        #expect(outcome.cancelled)
        #expect(outcome.notified == Array(reference.prefix(5)))
        #expect(outcome.history == input + reference.prefix(4))
        #expect(outcome.calls == 4)
        #expect(outcome.logits == Self.bits(rows[8].logits))
        #expect(outcome.next == Self.bits(rows[9].logits))
    }

    @Test(
        "An engine that has read tokens is refused before any call, drafter request or notification, and an input longer than the context gives the error of the sequential generation before any call"
    )
    func refusedBeforeTheStart() async throws {
        let fake = EngineFake()
        let engine = fake.engine(fixedState: false)
        try await engine.prefill([5, 9])
        let calls = fake.calls
        let logits = try Self.lastLogits(engine)
        var requests = 0
        var notified: [Int32] = []
        var thrown: (any Error)?
        do {
            _ = try await engine.generateSpeculatively(
                [2, 3], maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3,
                drafter: { _ in
                    requests += 1
                    return []
                },
                onToken: { notified.append($0) })
        } catch {
            thrown = error
        }
        #expect(thrown as? SpeculationError == .engineNotEmpty(tokens: 2))
        #expect(engine.tokens == [5, 9])
        #expect(fake.calls == calls)
        #expect(requests == 0)
        #expect(notified.isEmpty)
        #expect(try Self.lastLogits(engine) == logits)

        let input: [Int32] = [5, 9, 2, 3, 1]
        let sequential = EngineFake()
        await #expect(throws: EngineError.contextOverflow(needed: 5, limit: 4)) {
            _ = try await sequential.engine(contextLimit: 4, fixedState: false).generate(
                input, maxTokens: 24, stopTokens: [])
        }
        let short = EngineFake()
        let shortEngine = short.engine(contextLimit: 4, fixedState: false)
        await #expect(throws: EngineError.contextOverflow(needed: 5, limit: 4)) {
            _ = try await shortEngine.generateSpeculatively(
                input, maxTokens: 24, stopTokens: [], hiddenOutput: "hidden", maxDrafts: 3, drafter: { _ in [] })
        }
        #expect(sequential.calls.isEmpty)
        #expect(short.calls.isEmpty)
        #expect(shortEngine.tokens.isEmpty)
    }
}
