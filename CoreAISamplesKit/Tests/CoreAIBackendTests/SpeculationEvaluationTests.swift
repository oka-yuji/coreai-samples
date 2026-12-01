import Foundation
import Testing

@_spi(Verification) @testable import CoreAIBackend

let speculationItemsPath = ProcessInfo.processInfo.environment["COREAI_SPECULATION_ITEMS"] ?? ""

@Suite(.serialized, .timeLimit(.minutes(240)))
struct SpeculationEvaluationTests {
    struct ItemResult {
        let item: EvaluationItem
        var tokens: [Int32] = []
        var logits: [[Float16]] = []
        var run: SpeculativeGeneration?
        var error: String?
        var speculative: [String: Any] = [:]
        var sequential: [String: Any] = [:]
        var sequentialError: String?
        var comparison = ItemComparison()

        var band: String { EvaluationItem.band(item.inputIds.count) ?? "" }
        var outcome: ItemOutcome {
            ItemOutcome(band: band, outputTokens: tokens.count, error: error ?? sequentialError, comparison: comparison)
        }
    }

    static let stopTokens: Set<Int32> = [1, 106, 50]

    static func number(_ value: Double) -> Any { ModelIntegrationTests.number(value) }

    static func load(_ stats: Engine.LoadStats) -> [String: Any] {
        [
            "cached": stats.cached, "specialize_seconds": stats.specializeSeconds, "total_seconds": stats.totalSeconds,
            "cache_query_error": stats.cacheQueryError.map { $0 as Any } ?? NSNull(),
            "requested_compute_unit": stats.requestedComputeUnit ?? "",
            "expects_frequent_reshapes": stats.expectsFrequentReshapes ?? false,
        ]
    }

    static func reading(from before: Engine.Stats, to after: Engine.Stats) -> [String: Any] {
        [
            "tokens": after.prefillTokens + after.decodeTokens - before.prefillTokens - before.decodeTokens,
            "seconds": after.prefillSeconds + after.decodeSeconds - before.prefillSeconds - before.decodeSeconds,
        ]
    }

    static func acceptance(_ results: [ItemResult]) -> [String: Any] {
        let runs = results.compactMap { result in result.run.map { (run: $0, output: result.tokens.count) } }
        let rounds = runs.reduce(0) { $0 + $1.run.rounds }
        let advanced = runs.reduce(0) { $0 + min($1.output, $1.run.rounds + $1.run.acceptedTokens) }
        return [
            "items": runs.count, "rounds": rounds, "drafted_tokens": runs.reduce(0) { $0 + $1.run.draftedTokens },
            "accepted_tokens": runs.reduce(0) { $0 + $1.run.acceptedTokens },
            "output_tokens": runs.reduce(0) { $0 + $1.output }, "round_tokens": advanced,
            "tokens_per_round": rounds > 0 ? Double(advanced) / Double(rounds) as Any : NSNull(),
        ]
    }

    static func sampling(_ setting: SamplingSetting) -> [String: Any] {
        [
            "mode": "top_k_then_top_p", "top_k": SamplingSetting.topK, "top_p": SamplingSetting.topP,
            "temperature": Double(SamplingSetting.temperature), "seed": setting.seed,
            "item_seed": "seed &+ the index of the item in item_results, from 0",
        ]
    }

    static func comparison(_ value: ItemComparison, sampled: Bool) -> [String: Any] {
        var entry: [String: Any] = [
            "positions": value.positions, "max_probability_error": number(value.maxError),
            "mean_probability_error": value.positions > 0
                ? number(value.errorSum / Double(value.positions)) : NSNull(),
            "near_tie_swaps": value.nearTieSwaps, "mismatches": value.mismatches,
            "first_mismatch_position": value.firstMismatch.map { $0 as Any } ?? NSNull(),
            "non_finite": value.nonFinite, "chosen_not_top": value.chosenNotTop,
            "first_chosen_not_top_position": value.firstChosenNotTop.map { $0 as Any } ?? NSNull(),
        ]
        if sampled {
            entry["replay_mismatches"] = value.replayMismatches
            entry["first_replay_mismatch_position"] = value.firstReplayMismatch.map { $0 as Any } ?? NSNull()
            entry["sequential_choice_differs"] = value.sequentialChoiceDiffers
            entry["first_sequential_choice_differs_position"] =
                value.firstSequentialChoiceDiffers.map { $0 as Any } ?? NSNull()
        }
        if let largest = value.largest {
            entry["max_abs_logit_diff"] = [
                "value": number(Double(largest.value)), "position": largest.position,
                "sequential": ["rank": largest.ranks[0], "logit": number(Double(largest.logits[0]))],
                "speculative": ["rank": largest.ranks[1], "logit": number(Double(largest.logits[1]))],
            ]
        }
        return entry
    }

    static func band(_ verdict: BandVerdict, _ results: [ItemResult], sampled: Bool) -> [String: Any] {
        var entry: [String: Any] = [
            "items": verdict.items, "failed_items": verdict.failedItems, "errors": verdict.errors,
            "positions": verdict.positions, "max_probability_error": number(verdict.maxError),
            "mean_probability_error": verdict.meanError.map(number) ?? NSNull(), "non_finite": verdict.nonFinite,
            "near_tie_swaps": verdict.nearTieSwaps, "mismatches": verdict.mismatches,
            "chosen_not_top": verdict.chosenNotTop, "passed": verdict.passed, "acceptance": acceptance(results),
        ]
        if sampled {
            entry["replay_mismatches"] = verdict.replayMismatches
            entry["sequential_choice_differs"] = verdict.sequentialChoiceDiffers
        }
        return entry
    }

    static func itemReport(_ result: ItemResult, compared: Bool, sampled: Bool) -> [String: Any] {
        let stop =
            result.error == nil ? result.tokens.last.map { stopTokens.contains($0) ? "stop_token" : "limit" } : nil
        var entry: [String: Any] = [
            "id": result.item.id, "input_tokens": result.item.inputIds.count, "band": result.band,
            "output_tokens": result.tokens.count, "stop": stop.map { $0 as Any } ?? NSNull(),
            "speculative": result.speculative,
        ]
        if let error = result.error { entry["error"] = error }
        if compared {
            entry["sequential"] = result.sequential
            entry["comparison"] = comparison(result.comparison, sampled: sampled)
            entry["passed"] = result.outcome.passed
        }
        return entry
    }

    static func write(_ report: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .withoutOverwriting)
    }

    func speculate(
        _ bundle: ModelBundle, drafterURL: URL, sampling: SamplingSetting?, results: inout [ItemResult],
        report: inout [String: Any], stageURL: URL
    ) async throws {
        let loaded = try await MTPDrafter.load(contentsOf: drafterURL, function: "draft_7")
        let drafter = loaded.drafter
        report["drafter_load"] = Self.load(loaded.stats)
        report["draft_count"] = drafter.draftCount
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        report["speculative_engine_load"] = Self.load(engine.loadStats)
        var calls: [(position: Int, seconds: Double)] = []
        var memory: [String: Any]?
        for index in results.indices {
            try Task.checkCancellation()
            var tokens: [Int32] = []
            var logits: [[Float16]] = []
            var itemCalls: [(position: Int, seconds: Double)] = []
            var firstLogits: Duration?
            let choose = sampling.map { setting in
                var chooser = ItemChooser(setting, item: index)
                return { (logits: UnsafeBufferPointer<Float16>) in chooser.next(logits) }
            }
            engine.reset()
            let before = engine.stats
            let start = ContinuousClock.now
            do {
                let run = try await engine.generateSpeculatively(
                    results[index].item.inputIds, maxTokens: results[index].item.maxNewTokens,
                    stopTokens: Self.stopTokens, hiddenOutput: MTPDrafter.hiddenOutput, maxDrafts: drafter.draftCount,
                    copies: MTPDrafter.copies,
                    drafter: { request in
                        if memory == nil { memory = ModelIntegrationTests.processMemory() }
                        let start = ContinuousClock.now
                        let drafts = try await drafter.draft(request)
                        itemCalls.append((request.position, ModelIntegrationTests.seconds(ContinuousClock.now - start)))
                        return drafts
                    },
                    choose: choose,
                    onLogits: {
                        if firstLogits == nil { firstLogits = ContinuousClock.now - start }
                        tokens.append($0)
                        logits.append($1)
                    })
                results[index].run = run
                results[index].logits = logits
                results[index].speculative = ModelIntegrationTests.record(run)
                results[index].speculative["round_tokens"] = min(tokens.count, run.rounds + run.acceptedTokens)
            } catch {
                results[index].error = String(describing: error)
            }
            results[index].tokens = tokens
            results[index].speculative["generation_seconds"] = ModelIntegrationTests.seconds(
                ContinuousClock.now - start)
            if let firstLogits {
                results[index].speculative["first_logits_seconds"] = ModelIntegrationTests.seconds(firstLogits)
            }
            results[index].speculative["input_read"] = Self.reading(from: before, to: engine.stats)
            results[index].speculative["drafter_calls"] = ModelIntegrationTests.callTimes(itemCalls)
            results[index].speculative["kv_capacity"] = engine.kvCapacity
            calls += itemCalls
        }
        report["memory_first_drafter_call"] = memory ?? [:]
        report["memory_end_of_speculation"] = ModelIntegrationTests.processMemory()
        report["drafter_calls"] = ModelIntegrationTests.callTimes(calls)
        var stage = report
        stage["stage"] = "speculative"
        stage["item_results"] = results.map { Self.itemReport($0, compared: false, sampled: sampling != nil) }
        stage["acceptance"] = Self.acceptance(results)
        try Self.write(stage, to: stageURL)
    }

    func readSequentially(
        _ bundle: ModelBundle, mode: String, sampling: SamplingSetting?, results: inout [ItemResult],
        report: inout [String: Any]
    ) async throws {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        report["sequential_engine_load"] = Self.load(engine.loadStats)
        for index in results.indices where results[index].error == nil {
            try Task.checkCancellation()
            let input = results[index].item.inputIds
            var comparison = ItemComparison()
            var samplers = sampling.map { ItemSamplers($0, item: index) }
            engine.reset()
            let before = engine.stats
            let start = ContinuousClock.now
            do {
                if mode == "main" {
                    if input.count > 1 { try await engine.prefill(Array(input.dropLast()), usePrefillFunction: false) }
                    try await engine.step(input[input.count - 1])
                } else {
                    try await engine.prefill(input, usePrefillFunction: true)
                }
                let read = engine.stats
                results[index].sequential["input_read"] = Self.reading(from: before, to: read)
                for (position, token) in results[index].tokens.enumerated() {
                    let current = engine.logits()
                    if position == 0 {
                        results[index].sequential["first_logits_seconds"] = ModelIntegrationTests.seconds(
                            ContinuousClock.now - start)
                    }
                    let speculative = results[index].logits[position]
                    if let drawn = samplers?.draw(sequential: current, speculative: speculative) {
                        comparison.add(sequential: current, speculative: speculative, token: token, drawn: drawn)
                    } else {
                        comparison.add(sequential: current, speculative: speculative, token: token)
                    }
                    if position < results[index].tokens.count - 1 { try await engine.step(token) }
                }
                results[index].sequential["steps"] = engine.stats.decodeTokens - read.decodeTokens
                results[index].sequential["step_seconds"] = engine.stats.decodeSeconds - read.decodeSeconds
            } catch {
                let message = String(describing: error)
                results[index].sequentialError = message
                results[index].sequential["error"] = message
            }
            results[index].sequential["kv_capacity"] = engine.kvCapacity
            results[index].comparison = comparison
            results[index].logits = []
        }
        report["memory_end_of_sequential"] = ModelIntegrationTests.processMemory()
    }

    @Test(
        "With Gemma 4 31B and the MTP drafter asset, the logits of every token that the speculative generation of an evaluation item decides match a new engine forced along the same tokens within the contract rule",
        .enabled(if: !speculationItemsPath.isEmpty))
    func evaluationItemsWithTheDrafterAsset() async throws {
        let environment = ProcessInfo.processInfo.environment
        let drafterPath = try #require(
            environment["COREAI_SPECULATION_DRAFTER"], "COREAI_SPECULATION_DRAFTER must name the drafter asset folder")
        let reportURL = URL(
            filePath: try #require(
                environment["COREAI_SPECULATION_ITEMS_REPORT"],
                "COREAI_SPECULATION_ITEMS_REPORT must name a new report file"))
        let stageURL = reportURL.deletingPathExtension().appendingPathExtension("speculative.json")
        for url in [reportURL, stageURL] {
            let path = url.path(percentEncoded: false)
            try #require(!FileManager.default.fileExists(atPath: path), "The report file already exists: \(path)")
        }
        let mode = environment["COREAI_SPECULATION_SEQUENTIAL"] ?? "function"
        try #require(["function", "main"].contains(mode), "COREAI_SPECULATION_SEQUENTIAL must be function or main")
        let sampling = try environment["COREAI_SPECULATION_SEED"].map { text in
            SamplingSetting(seed: try #require(UInt64(text), "COREAI_SPECULATION_SEED must be a decimal UInt64"))
        }
        let sampled = sampling != nil
        try #require(!speculationBundlePath.isEmpty, "COREAI_SPECULATION_BUNDLE must name the bundle")
        let bundle = try ModelBundle(url: URL(filePath: speculationBundlePath))
        try #require(bundle.sourceModelID == "google/gemma-4-31B-it")
        let data = try Data(contentsOf: URL(filePath: speculationItemsPath))
        var results = try EvaluationItem.read(data, vocabulary: bundle.vocabSize).map { ItemResult(item: $0) }
        let labels = EvaluationItem.bands.compactMap { EvaluationItem.band($0.lowerBound) }
        var report: [String: Any] = [
            "bundle": bundle.name, "main_hash": bundle.mainHash ?? NSNull(), "sequential_read": mode,
            "items": results.count, "items_sha256": EvaluationItem.digest(data),
            "band_items": Dictionary(
                uniqueKeysWithValues: labels.map { label in (label, results.count { $0.band == label }) }),
            "limits": [
                "max_probability_error": BandVerdict.errorLimit, "band_mean_probability_error": BandVerdict.meanLimit,
                "near_tie_ticks": StateCheck.toleranceTicks,
            ],
            "stop_tokens": Self.stopTokens.sorted(),
        ]
        if let sampling { report["sampling"] = Self.sampling(sampling) }
        do {
            try await speculate(
                bundle, drafterURL: URL(filePath: drafterPath), sampling: sampling, results: &results,
                report: &report, stageURL: stageURL)
            try await readSequentially(bundle, mode: mode, sampling: sampling, results: &results, report: &report)
        } catch {
            report["error"] = String(describing: error)
        }
        report["memory_after_release"] = ModelIntegrationTests.processMemory()
        let verdicts = BandVerdict.judge(results.map(\.outcome))
        var total = BandVerdict()
        for result in results { total.add(result.outcome) }
        let passed = report["error"] == nil && BandVerdict.passed(verdicts)
        var overall = Self.band(total, results, sampled: sampled)
        overall["passed"] = passed
        report["overall"] = overall
        var bands: [String: Any] = [:]
        for label in labels {
            let members = results.filter { $0.band == label }
            bands[label] = verdicts[label].map { Self.band($0, members, sampled: sampled) as Any } ?? "not_evaluated"
        }
        report["bands"] = bands
        report["item_results"] = results.map { Self.itemReport($0, compared: true, sampled: sampled) }
        report["passed"] = passed
        try Self.write(report, to: reportURL)
        let failed = results.filter { !$0.outcome.passed }.map(\.item.id)
        print("speculation items passed=\(passed) failed=\(failed) bands=\(verdicts.mapValues(\.passed))")
        #expect(report["error"] == nil, "The run stopped: \(report["error"] ?? "")")
        #expect(passed, "Items that did not pass: \(failed)")
    }
}
