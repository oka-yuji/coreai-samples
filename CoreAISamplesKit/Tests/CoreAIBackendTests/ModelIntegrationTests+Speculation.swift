import CoreAI
import Darwin
import Foundation
import Testing

@_spi(Verification) @testable import CoreAIBackend

let speculationBundlePath = ProcessInfo.processInfo.environment["COREAI_SPECULATION_BUNDLE"] ?? ""

extension ModelIntegrationTests {
    private static let speculationText =
        "A small river runs past the old mill at the edge of the village. "
        + "In spring the water rises, the wheel turns faster, and the miller opens the gates before dawn. "
        + "Children walk along the bank to school and count the ducks that rest under the stone bridge. "

    private static let speculationOutputTokens = 64

    private func speculationInputs(_ bundle: ModelBundle) async throws -> [(name: String, tokens: [Int32])] {
        let tokenizer = try await bundle.loadTokenizer()
        let bos = try #require(tokenizer.bosTokenId)
        let text = tokenizer.encode(text: String(repeating: Self.speculationText, count: 30), addSpecialTokens: false)
        let tokens = ([bos] + text).map(Int32.init)
        try #require(tokens.count >= 1_100)
        return [("short", Array(tokens.prefix(64))), ("long", Array(tokens.prefix(1_100)))]
    }

    private func sequentialGeneration(_ bundle: ModelBundle, input: [Int32]) async throws
        -> (tokens: [Int32], logits: [[Float16]])
    {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try await engine.prefill(Array(input.dropLast()), usePrefillFunction: false)
        try await engine.step(input[input.count - 1])
        var tokens: [Int32] = []
        var logits: [[Float16]] = []
        while true {
            tokens.append(engine.greedyToken())
            logits.append(engine.logits())
            if tokens.count == Self.speculationOutputTokens { return (tokens, logits) }
            try await engine.step(tokens[tokens.count - 1])
        }
    }

    private func speculativeGeneration(
        _ bundle: ModelBundle, input: [Int32], maxDrafts: Int, drafter: (DraftRequest) async throws -> [Int32]
    ) async throws -> (observed: [(token: Int32, logits: [Float16])], record: SpeculativeGeneration) {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        var observed: [(token: Int32, logits: [Float16])] = []
        let record = try await engine.generateSpeculatively(
            input, maxTokens: Self.speculationOutputTokens, stopTokens: [], hiddenOutput: MTPDrafter.hiddenOutput,
            maxDrafts: maxDrafts, copies: MTPDrafter.copies, drafter: drafter,
            onLogits: { observed.append(($0, $1)) })
        return (observed, record)
    }

    private static func compareObserved(
        _ base: (tokens: [Int32], logits: [[Float16]]), _ observed: [(token: Int32, logits: [Float16])]
    ) -> [String: Any] {
        var compared = 0
        var maxError = 0.0
        var maxDiff: Float = 0
        var swap: Int?
        var mismatch: Int?
        for (index, entry) in observed.enumerated() where index < base.tokens.count {
            let reference = base.logits[index]
            guard entry.logits.count == reference.count, reference.count > 1 else {
                mismatch = index
                break
            }
            let check = StateCheck(current: reference, reread: entry.logits)
            compared += 1
            maxError = max(maxError, probabilityError(reference, entry.logits))
            maxDiff = max(maxDiff, check.maxAbsDiff)
            if !check.passed {
                mismatch = index
                break
            }
            if entry.token != base.tokens[index] {
                swap = index
                break
            }
        }
        let rows = base.logits + observed.map { $0.logits }
        let nonFinite = rows.reduce(0) { $0 + $1.count(where: { !$0.isFinite }) }
        let passed = observed.count == base.tokens.count && mismatch == nil && maxError <= 0.03 && nonFinite == 0
        return [
            "passed": passed, "positions": observed.count, "compared_positions": compared,
            "uncompared_positions": base.tokens.count - compared, "near_tie_swaps": swap == nil ? 0 : 1,
            "near_tie_swap_position": swap.map { $0 as Any } ?? NSNull(),
            "top1_mismatch_position": mismatch.map { $0 as Any } ?? NSNull(),
            "max_probability_error": number(maxError), "max_abs_logit_diff": number(Double(maxDiff)),
            "non_finite": nonFinite,
        ]
    }

    private static func seconds(_ duration: Duration) -> Double {
        duration / .seconds(1)
    }

    private static func record(_ run: SpeculativeGeneration) -> [String: Any] {
        [
            "rounds": run.rounds, "drafted_tokens": run.draftedTokens, "accepted_tokens": run.acceptedTokens,
            "copy_seconds": seconds(run.copyTime), "drafter_seconds": seconds(run.drafterTime),
            "verification_seconds": seconds(run.verificationTime),
        ]
    }

    private static func callTimes(_ calls: [(position: Int, seconds: Double)]) -> [String: Any] {
        guard let first = calls.first else { return ["calls": 0] }
        let rest = calls.dropFirst().map { $0.seconds * 1_000 }.sorted()
        var times: [String: Any] = [
            "calls": calls.count, "first_ms": first.seconds * 1_000,
            "positions": [calls.map { $0.position }.min() ?? 0, calls.map { $0.position }.max() ?? 0],
        ]
        if let last = rest.last {
            times["rest_median_ms"] = (rest[(rest.count - 1) / 2] + rest[rest.count / 2]) / 2
            times["rest_max_ms"] = last
        }
        return times
    }

    private static func processMemory() -> [String: Any] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return ["task_info": Int(result)] }
        return ["phys_footprint": info.phys_footprint, "resident_size": info.resident_size]
    }

    private static func stateLayouts(_ bundle: ModelBundle) -> [String: Any] {
        do {
            guard
                let model = try AIModelCache.default.model(
                    for: bundle.modelURL, options: Engine.specializationOptions()),
                let descriptor = model.functionDescriptor(for: "main")
            else { return ["error": "The specialized asset is not in the cache"] }
            var layouts: [String: Any] = [:]
            for name in descriptor.stateNames {
                guard case .ndArray(let state) = descriptor.stateDescriptor(of: name) else { continue }
                var entries: [String: Any] = [:]
                for capacity in [256, 512, 1_024, 2_048] {
                    let shape = state.shape.map { $0 < 0 ? capacity : $0 }
                    let strides = state.resolvingDynamicDimensions(shape).preferredStrides
                    let rowMajor = shape.indices.map { shape[($0 + 1)...].reduce(1, *) }
                    entries[String(capacity)] = [
                        "shape": shape, "preferred_strides": strides, "contiguous": strides == rowMajor,
                        "interleaved": state.interleaveLayout != nil,
                    ]
                }
                layouts[name] = entries
            }
            return layouts
        } catch {
            return ["error": String(describing: error)]
        }
    }

    private func speculationScenes(
        _ bundle: ModelBundle, drafterURL: URL, inputs: [(name: String, tokens: [Int32])]
    ) async -> (passed: [String: Bool], report: [String: Any]) {
        let loaded: (drafter: MTPDrafter, stats: Engine.LoadStats)
        do {
            loaded = try await MTPDrafter.load(contentsOf: drafterURL, function: "draft_7")
        } catch {
            return (["drafter_load": false], ["drafter_load": ["error": String(describing: error)]])
        }
        let drafter = loaded.drafter
        var report: [String: Any] = [
            "drafter_load": [
                "cached": loaded.stats.cached, "specialize_seconds": loaded.stats.specializeSeconds,
                "total_seconds": loaded.stats.totalSeconds,
                "cache_query_error": loaded.stats.cacheQueryError.map { $0 as Any } ?? NSNull(),
                "requested_compute_unit": loaded.stats.requestedComputeUnit ?? "",
                "expects_frequent_reshapes": loaded.stats.expectsFrequentReshapes ?? false,
            ],
            "draft_count": drafter.draftCount,
        ]
        var passed: [String: Bool] = [:]
        let vocabulary = Int32(bundle.vocabSize)
        for (name, input) in inputs {
            var results: [String: Any] = ["input_tokens": input.count]
            let base: (tokens: [Int32], logits: [[Float16]])
            do {
                base = try await sequentialGeneration(bundle, input: input)
            } catch {
                results["sequential"] = ["error": String(describing: error)]
                passed["\(name).sequential"] = false
                report[name] = results
                continue
            }
            for kind in ["real", "accepting", "rejecting"] {
                var calls: [(position: Int, seconds: Double)] = []
                var memory: [String: Any]?
                do {
                    let run = try await speculativeGeneration(bundle, input: input, maxDrafts: drafter.draftCount) {
                        request in
                        guard kind == "real" else {
                            let start = min(request.position - input.count + 1, base.tokens.count)
                            let next = base.tokens[start..<min(start + request.count, base.tokens.count)]
                            return kind == "accepting" ? Array(next) : next.map { ($0 + 1) % vocabulary }
                        }
                        if memory == nil { memory = Self.processMemory() }
                        let start = ContinuousClock.now
                        let drafts = try await drafter.draft(request)
                        calls.append((request.position, Self.seconds(ContinuousClock.now - start)))
                        return drafts
                    }
                    var result = Self.compareObserved(base, run.observed)
                    result.merge(Self.record(run.record)) { $1 }
                    if kind == "real" {
                        result["drafter_calls"] = Self.callTimes(calls)
                        result["memory_after_load"] = memory ?? [:]
                    }
                    passed["\(name).\(kind)"] = result["passed"] as? Bool == true
                    results[kind] = result
                } catch {
                    results[kind] = ["passed": false, "error": String(describing: error)]
                    passed["\(name).\(kind)"] = false
                }
            }
            report[name] = results
        }
        return (passed, report)
    }

    @Test(
        "On the first layers of Gemma 4 31B with the MTP drafter asset, the speculation loop with the real, an accepting and a rejecting drafter gives logits for every output token that match the sequential generation within the contract rule",
        .enabled(if: !speculationBundlePath.isEmpty))
    func speculationWithTheDrafterAsset() async throws {
        let environment = ProcessInfo.processInfo.environment
        let drafterPath = try #require(
            environment["COREAI_SPECULATION_DRAFTER"], "COREAI_SPECULATION_DRAFTER must name the drafter asset folder")
        let reportPath = try #require(
            environment["COREAI_SPECULATION_REPORT"], "COREAI_SPECULATION_REPORT must name a new report file")
        try #require(
            !FileManager.default.fileExists(atPath: reportPath), "The report file already exists: \(reportPath)")
        let bundle = try ModelBundle(url: URL(filePath: speculationBundlePath))
        try #require(bundle.sourceModelID == "google/gemma-4-31B-it")
        let inputs = try await speculationInputs(bundle)
        let scenes = await speculationScenes(bundle, drafterURL: URL(filePath: drafterPath), inputs: inputs)
        var report = scenes.report
        report["bundle"] = bundle.name
        report["main_hash"] = bundle.mainHash ?? NSNull()
        report["output_tokens"] = Self.speculationOutputTokens
        report["memory_after_release"] = Self.processMemory()
        report["state_layouts"] = Self.stateLayouts(bundle)
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(filePath: reportPath), options: .withoutOverwriting)
        let passed = scenes.passed.sorted { $0.key < $1.key }
        print("speculation passed=\(passed)")
        #expect(passed.count == 6)
        for (name, value) in passed {
            #expect(value, "\(name) did not pass")
        }
    }
}
