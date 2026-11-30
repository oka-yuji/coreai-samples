import Foundation
import Testing

@_spi(Verification) @testable import CoreAIBackend

@Suite struct PerformancePlanTests {
    typealias Slot = PerformancePlan.Slot

    static let digests = [
        "5,6": "e96f71a6079688ae6f7063cb93d59d5d80d15287032b2b777d77c0f6e15452e2",
        "7,8,9": "57a770bf9f606fd425994d412b11428dd9ce3306e14491df578d1d5298762246",
        "1,2": "17f8af97ad4a7f7639a4c9171d5185cbafb85462877a4746c21bdb0a4f940ca0",
        "3,4,5": "a752d8ffaabe4c4d8a7a10cbdb2ee1525130a56a8290eef5d8a695434c49928f",
        "7,1": "8562833fecbcb5fcb12269d8a9dd1e60ae02c0b37524e092dc240d4631414d57",
        "plan": "64879f7d6b960a01909762d911a32d4582c20010c5641ee90278b644a9e3b525",
    ]

    static let fixedItems: [PerformancePlan.Fixed.Item] = [
        .init(id: "a2", inputSha256: digests["5,6"] ?? "", length: 2, tokenCount: 2),
        .init(id: "b2", inputSha256: digests["1,2"] ?? "", length: 2, tokenCount: 2),
        .init(id: "a3", inputSha256: digests["7,8,9"] ?? "", length: 3, tokenCount: 3),
        .init(id: "b3", inputSha256: digests["3,4,5"] ?? "", length: 3, tokenCount: 3),
    ]

    static let inputs = [
        EvaluationItem(id: "b3", inputIds: [3, 4, 5], inputSha256: "", maxNewTokens: 4),
        EvaluationItem(id: "a2", inputIds: [5, 6], inputSha256: "", maxNewTokens: 4),
        EvaluationItem(id: "a3", inputIds: [7, 8, 9], inputSha256: "", maxNewTokens: 4),
        EvaluationItem(id: "b2", inputIds: [1, 2], inputSha256: "", maxNewTokens: 4),
    ]

    static func plan(items: [PerformancePlan.Fixed.Item] = fixedItems, version: String = "v1") throws
        -> PerformancePlan
    {
        try PerformancePlan(
            constants: .init(version: "v1", document: "plan.md", seed: 7, lengths: [3, 2], maxNewTokens: 4),
            fixed: .init(planVersion: version, items: items), document: Data("plan".utf8))
    }

    enum Refusal: CaseIterable, Sendable, CustomTestStringConvertible {
        case duplicate, missing, unexpected, digest, length, tokenCount

        var testDescription: String { String(describing: self) }

        var items: [EvaluationItem] {
            let extra = EvaluationItem(id: "c2", inputIds: [1, 2], inputSha256: "", maxNewTokens: 4)
            return switch self {
            case .duplicate: inputs + [inputs[1]]
            case .missing: Array(inputs.dropFirst())
            case .unexpected: inputs + [extra]
            case .digest:
                inputs.map { $0.id == "b2" ? .init(id: "b2", inputIds: [2, 1], inputSha256: "", maxNewTokens: 4) : $0 }
            case .length:
                inputs.map { $0.id == "b3" ? .init(id: "b3", inputIds: [1, 2], inputSha256: "", maxNewTokens: 4) : $0 }
            case .tokenCount: inputs
            }
        }

        var fixed: [PerformancePlan.Fixed.Item] {
            switch self {
            case .length:
                fixedItems.dropLast() + [.init(id: "b3", inputSha256: digests["1,2"] ?? "", length: 3, tokenCount: 2)]
            case .tokenCount:
                fixedItems.dropLast() + [.init(id: "b3", inputSha256: digests["3,4,5"] ?? "", length: 3, tokenCount: 4)]
            default: fixedItems
            }
        }

        var failure: PerformancePlan.Failure {
            switch self {
            case .duplicate: .duplicate("a2")
            case .missing: .missing(["b3"])
            case .unexpected: .unexpected(["c2"])
            case .digest: .digest("b2")
            case .length, .tokenCount: .length("b3")
            }
        }
    }

    static func speculativeLog(stopAt index: Int) -> ConversationLog {
        var log = ConversationLog()
        var tokens: [Int32] = [10, 11, 12, 20, 14, 15, 16, 17, 18, 19]
        tokens[index] = index == 4 ? 106 : 50
        for (offset, token) in tokens.enumerated() { log.confirm(token, at: .milliseconds(250 * (offset + 1))) }
        log.calls = [(1, [11, 12, 13]), (4, Array(tokens[4...6])), (8, [18, 30])]
        return log
    }

    @Test("The pinned plan files give the plan version, seed, lengths, output tokens and base order of the plan table")
    func pinnedPlan() throws {
        let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let plan = try PerformancePlan.load(repository: repository)
        #expect(plan.constants.version == "G31-PP-v1")
        #expect(plan.sha256 == "d00dad3ef33d2ac6488bc15d00342d62b3dd67e343e9aa32b7ff3962144cfcea")
        #expect(plan.constants.seed == 20_261_130)
        #expect(plan.constants.lengths == [512, 4_096, 16_384])
        #expect(plan.constants.maxNewTokens == 256)
        let base = [
            "perf-free-ja-4096-01", "perf-free-ja-4096-02", "perf-reading-ja-4096-01", "perf-reading-ja-4096-02",
            "perf-code-4096-01", "perf-code-4096-02", "perf-extract-4096-01", "perf-extract-4096-02",
        ]
        #expect(plan.base(4_096) == base)
        #expect(plan.schedule(round: 0, sampling: false) == [Slot(length: 4_096, position: 1, input: base[0])])
        #expect(
            plan.schedule(round: 1, sampling: true)
                == [Slot(length: 4_096, position: 0, input: base[0])]
                + base.indices.map { Slot(length: 4_096, position: $0 + 1, input: base[$0]) })
        let round = plan.schedule(round: 2, sampling: false)
        #expect(round.map(\.length) == [512, 4_096, 16_384].flatMap { Array(repeating: $0, count: 9) })
        #expect(round[9] == Slot(length: 4_096, position: 0, input: "perf-reading-ja-4096-02"))
        #expect(round[15] == Slot(length: 4_096, position: 6, input: "perf-free-ja-4096-01"))
        #expect(round[18] == Slot(length: 16_384, position: 0, input: "perf-reading-ja-16384-02"))
    }

    @Test("Inputs are accepted when every planned id is present once with its pinned digest and length")
    func inputsAreAccepted() throws {
        let inputs = try Self.plan().check(Self.inputs)
        #expect(inputs == ["a2": [5, 6], "b2": [1, 2], "a3": [7, 8, 9], "b3": [3, 4, 5]])
    }

    @Test("Inputs are refused for each fault before any model is read", arguments: Refusal.allCases)
    func inputsAreRefused(_ refusal: Refusal) throws {
        let plan = try Self.plan(items: refusal.fixed)
        #expect(throws: refusal.failure) { try plan.check(refusal.items) }
    }

    @Test("The plan files must have the SHA-256 that the table of the plan document pins, and the table must list them")
    func pinnedFiles() {
        let digests = [
            "a": "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb",
            "b": "3e23e8160039594a33894f6564e1b1348bbd7a0088d42c4acb73eeaed59c009d",
        ]
        let table = "| File | SHA-256 |\n|---|---|\n| `x/a.json` | `\(digests["a"] ?? "")` |\n"
        let document = Data((table + "| `x/b.json` | `\(digests["b"] ?? "")` |\n\nText.\n").utf8)
        let files = [(path: "x/a.json", data: Data("a".utf8)), (path: "x/b.json", data: Data("b".utf8))]
        #expect(throws: Never.self) { try PerformancePlan.checkPins(document: document, files: files) }
        #expect(throws: PerformancePlan.Failure.pin("x/a.json")) {
            try PerformancePlan.checkPins(document: document, files: [("x/a.json", Data("c".utf8)), files[1]])
        }
        #expect(throws: PerformancePlan.Failure.pin("x/b.json")) {
            try PerformancePlan.checkPins(document: document, files: [files[0], ("x/b.json", Data("a".utf8))])
        }
        #expect(throws: PerformancePlan.Failure.unpinned("x/b.json")) {
            try PerformancePlan.checkPins(document: Data(table.utf8), files: files)
        }
    }

    @Test(
        "A checkout whose constants differ from the SHA-256 pinned by the plan document is refused before reading inputs"
    )
    func changedConstantsAreRefused() throws {
        let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let checkout = FileManager.default.temporaryDirectory.appending(path: "performance-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: checkout) }
        let paths = [
            "Tools/LLMEvaluation/performance-plan.json", "Tools/LLMEvaluation/sets/performance.json",
            "docs/specs/gemma4-31b-performance-plan.md",
        ]
        for path in paths {
            try FileManager.default.createDirectory(
                at: checkout.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: repository.appending(path: path), to: checkout.appending(path: path))
        }
        #expect(throws: Never.self) { try PerformancePlan.load(repository: checkout) }
        let constants = checkout.appending(path: paths[0])
        let text = try String(contentsOf: constants, encoding: .utf8)
        try Data(text.replacingOccurrences(of: "\"seed\": 20261130", with: "\"seed\": 20261131").utf8).write(
            to: constants)
        #expect(throws: PerformancePlan.Failure.pin(paths[0])) { try PerformancePlan.load(repository: checkout) }
    }

    @Test(
        "A cold process needs a miss without a query error for every asset and a warm one a hit",
        arguments: [
            (false, true, nil, []), (false, false, nil, ["main: miss"]), (false, false, "x", ["main: query error"]),
            (true, true, nil, ["main: hit"]), (true, false, nil, []), (true, false, "x", ["main: query error"]),
        ] as [(Bool, Bool, String?, [String])])
    func plannedLoads(cold: Bool, cached: Bool, queryError: String?, unplanned: [String]) {
        #expect(PerformanceProcess.unplannedLoads([("main", Self.stats(cached, queryError))], cold: cold) == unplanned)
    }

    @Test("Every asset of the configuration is judged and an unplanned one is named")
    func plannedLoadsOfTwoAssets() {
        let loads = [("main", Self.stats(false)), ("drafter", Self.stats(true))]
        #expect(PerformanceProcess.unplannedLoads(loads, cold: true) == ["drafter: hit"])
        #expect(PerformanceProcess.unplannedLoads(loads, cold: false) == ["main: miss"])
        #expect(
            PerformanceProcess.unplannedLoads(
                [("main", Self.stats(true)), ("drafter", Self.stats(false, "x"))], cold: false)
                == ["drafter: query error"])
        #expect(
            PerformanceProcess.unplannedLoads(
                [("main", Self.stats(false)), ("drafter", Self.stats(false))], cold: true
            ).isEmpty)
    }

    static func stats(_ cached: Bool, _ queryError: String? = nil) -> Engine.LoadStats {
        Engine.LoadStats(
            cached: cached, specializeSeconds: 0, totalSeconds: 1, requestedComputeUnit: nil,
            expectsFrequentReshapes: nil, cacheQueryError: queryError)
    }

    @Test("A plan whose constants and fixed values carry different versions is refused")
    func versionsMustAgree() {
        #expect(throws: PerformancePlan.Failure.version(plan: "v1", inputs: "v2")) { try Self.plan(version: "v2") }
    }

    @Test("Round r starts at position three times r minus one of the base order and wraps around")
    func roundOrder() {
        let base = ["1", "2", "3", "4", "5", "6", "7", "8"]
        #expect(PerformancePlan.rotated(base, round: 1) == base)
        #expect(PerformancePlan.rotated(base, round: 2) == ["4", "5", "6", "7", "8", "1", "2", "3"])
        #expect(PerformancePlan.rotated(base, round: 3) == ["7", "8", "1", "2", "3", "4", "5", "6"])
        #expect([1, 2, 3].map { PerformancePlan.rotated(base, round: $0).firstIndex(of: "1") } == [0, 5, 2])
    }

    @Test(
        "A process runs its lengths in ascending order, each beginning with a discarded conversation of the first input of the round order"
    )
    func processSchedule() throws {
        let plan = try Self.plan()
        #expect(
            plan.schedule(round: 2, sampling: false) == [
                Slot(length: 2, position: 0, input: "b2"), Slot(length: 2, position: 1, input: "b2"),
                Slot(length: 2, position: 2, input: "a2"), Slot(length: 3, position: 0, input: "b3"),
                Slot(length: 3, position: 1, input: "b3"), Slot(length: 3, position: 2, input: "a3"),
            ])
        #expect(plan.schedule(round: 3, sampling: false).map(\.input) == ["a2", "a2", "b2", "a3", "a3", "b3"])
    }

    @Test("Prefill, time to first token, decode per token and total follow the plan from the times of a conversation")
    func times() {
        var log = ConversationLog()
        log.prefill = .milliseconds(750)
        for (token, time) in zip([7, 1, 9, 106] as [Int32], [1_000, 1_250, 1_500, 2_500]) {
            log.confirm(token, at: .milliseconds(time))
        }
        #expect(log.times(outputTokens: 4) == .init(prefill: 0.75, ttft: 1, decode: 0.5, total: 2.5))
        log.confirmed.removeLast()
        #expect(log.times(outputTokens: 4) == .init(prefill: 0.75, ttft: 1, decode: nil, total: nil))
        #expect(ConversationLog().times(outputTokens: 4) == .init())
    }

    @Test("The first stop token gives its position, time and the tokens confirmed after it without speculation")
    func firstStopWithoutSpeculation() {
        var log = ConversationLog()
        for (token, time) in zip([7, 1, 9, 106] as [Int32], [1_000, 1_250, 1_500, 2_500]) {
            log.confirm(token, at: .milliseconds(time))
        }
        let stop = ConversationLog.FirstStop(
            position: 1, seconds: 1.25, tokensAfter: 2, roundsAfter: nil, draftedAfter: nil, acceptedAfter: nil)
        #expect(log.firstStop([1, 106, 50], speculative: false) == stop)
        #expect(ConversationLog().firstStop([1, 106, 50], speculative: false) == nil)
    }

    @Test(
        "With speculation the rounds, drafts and acceptances that start after the first stop token are counted from the drafter calls"
    )
    func firstStopWithSpeculation() {
        let drafted = Self.speculativeLog(stopAt: 4)
        #expect(
            drafted.rounds == [
                .init(confirmed: 1, drafted: 3, accepted: 2), .init(confirmed: 4, drafted: 3, accepted: 3),
                .init(confirmed: 8, drafted: 2, accepted: 1),
            ])
        #expect(
            drafted.firstStop([1, 106, 50], speculative: true)
                == .init(position: 4, seconds: 1.25, tokensAfter: 5, roundsAfter: 1, draftedAfter: 2, acceptedAfter: 1))
        #expect(
            Self.speculativeLog(stopAt: 7).firstStop([1, 106, 50], speculative: true)
                == .init(position: 7, seconds: 2, tokensAfter: 2, roundsAfter: 1, draftedAfter: 2, acceptedAfter: 1))
        var log = drafted
        #expect(log.roundsDiffer == nil)
        log.speculation = SpeculativeGeneration(rounds: 3, draftedTokens: 8, acceptedTokens: 6)
        #expect(log.roundsDiffer == nil)
        log.speculation = SpeculativeGeneration(rounds: 3, draftedTokens: 8, acceptedTokens: 7)
        #expect(log.roundsDiffer != nil)
    }

    @Test(
        "Conversation and process rows carry the keys of the record table and write absent values as null on one line")
    func recordRows() throws {
        let plan = try Self.plan()
        let process = PerformanceProcess(
            plan: plan, mainHash: "m", drafterHash: nil, draftCount: 0, sampling: false, round: 1)
        var log = ConversationLog()
        log.prefill = .milliseconds(750)
        log.confirm(7, at: .seconds(1))
        log.confirm(1, at: .milliseconds(1_250))
        log.capacityStart = 256
        log.capacityEnd = 512
        log.steps = (1, 0.25)
        let line = try PerformanceProcess.line(
            process.conversation(Slot(length: 2, position: 0, input: "a2"), input: [5, 6], log: log))
        let text = String(decoding: line, as: UTF8.self)
        #expect(text.hasSuffix("}\n") && text.dropLast().allSatisfy { $0 != "\n" })
        #expect(text.contains(#""discarded":true"#) && text.contains(#""seed":null"#))
        let row = try #require(try JSONSerialization.jsonObject(with: line) as? NSDictionary)
        let expected: NSDictionary = [
            "record": "conversation", "plan_version": "v1", "plan_sha256": Self.digests["plan"] ?? "",
            "configuration": ["main_hash": "m", "drafter_hash": NSNull(), "draft_count": 0], "mode": "greedy",
            "seed": NSNull(), "round": 1, "position": 0, "discarded": true, "input_id": "a2",
            "input_sha256": Self.digests["5,6"] ?? "", "input_tokens": 2, "output_tokens": 2,
            "output_sha256": Self.digests["7,1"] ?? "", "kv_capacity_start": 256, "kv_capacity_end": 512,
            "prefill_seconds": 0.75, "ttft_seconds": 1, "decode_seconds_per_token": NSNull(), "total_seconds": NSNull(),
            "first_stop": [
                "position": 1, "seconds": 1.25, "tokens_after": 0, "rounds_after": NSNull(), "drafted_after": NSNull(),
                "accepted_after": NSNull(),
            ],
            "speculation": NSNull(), "steps": ["count": 1, "seconds": 0.25], "error": NSNull(),
        ]
        #expect(row == expected)
        let stats = Engine.LoadStats(
            cached: true, specializeSeconds: 0, totalSeconds: 2.5, requestedComputeUnit: nil,
            expectsFrequentReshapes: nil, cacheQueryError: nil)
        let memory: [String: Any] = [
            "resident_size": 1, "phys_footprint": 2, "max_resident_size": 3, "lifetime_peak_footprint": NSNull(),
        ]
        let processLine = try PerformanceProcess.line(
            process.process(
                environment: ["commit": "c", "build": "debug", "os_build": "o", "machine": "x", "model_revision": "r"],
                sampler: nil, loads: ["main": PerformanceProcess.load(stats), "drafter": NSNull()], memory: memory))
        let processRow = try #require(try JSONSerialization.jsonObject(with: processLine) as? NSDictionary)
        let processExpected: NSDictionary = [
            "record": "process", "plan_version": "v1", "plan_sha256": Self.digests["plan"] ?? "",
            "configuration": ["main_hash": "m", "drafter_hash": NSNull(), "draft_count": 0], "mode": "greedy",
            "seed": NSNull(), "round": 1, "cold": false, "commit": "c", "build": "debug", "os_build": "o",
            "machine": "x", "model_revision": "r", "sampler": NSNull(),
            "loads": ["main": ["cached": true, "specialize_seconds": 0, "total_seconds": 2.5], "drafter": NSNull()],
            "memory": memory,
        ]
        #expect(processRow == processExpected)
        let cold = PerformanceProcess(
            plan: plan, mainHash: "m", drafterHash: "d", draftCount: 7, sampling: false, round: 0)
        #expect(cold.process(environment: [:], sampler: nil, loads: [:], memory: [:])["cold"] as? Bool == true)
        var drafted = Self.speculativeLog(stopAt: 4)
        drafted.speculation = SpeculativeGeneration(rounds: 3, draftedTokens: 8, acceptedTokens: 6)
        let speculative = cold.conversation(Slot(length: 4_096, position: 1, input: "a2"), input: [5, 6], log: drafted)
        #expect((speculative["first_stop"] as? [String: Any])?["accepted_after"] as? Int == 1)
        #expect(
            (speculative["speculation"] as? [String: Any]).map { Set($0.keys) } == [
                "rounds", "drafted_tokens", "accepted_tokens", "drafter_seconds", "verification_seconds",
                "copy_seconds",
            ])
        #expect(speculative["discarded"] as? Bool == false && speculative["error"] is NSNull)
        drafted.speculation = SpeculativeGeneration(rounds: 3, draftedTokens: 8, acceptedTokens: 7)
        let differing = cold.conversation(Slot(length: 4_096, position: 1, input: "a2"), input: [5, 6], log: drafted)
        #expect(differing["error"] is String)
    }
}
