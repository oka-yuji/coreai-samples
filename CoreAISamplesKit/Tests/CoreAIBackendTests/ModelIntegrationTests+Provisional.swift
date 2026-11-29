import Foundation
import Testing

@_spi(Verification) @testable import CoreAIBackend

let provisionalBundlePath = ProcessInfo.processInfo.environment["COREAI_PROVISIONAL_BUNDLE"] ?? ""

extension ModelIntegrationTests {
    private static let provisionalText =
        "The old lighthouse keeper climbed the narrow stairs every evening to light the lamp. "
        + "From the top he could see the harbor, the fishing boats and the dark line of the hills. "
        + "One winter night a storm came from the west, and he kept the light burning until morning. "

    private func provisionalTokens(_ bundle: ModelBundle) async throws -> [Int32] {
        let tokenizer = try await bundle.loadTokenizer()
        let bos = try #require(tokenizer.bosTokenId)
        let text = tokenizer.encode(text: String(repeating: Self.provisionalText, count: 8), addSpecialTokens: false)
        let tokens = [bos] + text
        try #require(tokens.count >= 300)
        return tokens.prefix(300).map(Int32.init)
    }

    private func keptRun(
        _ bundle: ModelBundle, prefix: [Int32], read: [Int32], keep: Int, next: [Int32]
    ) async throws -> (logits: [[Float16]], hidden: [Float16], rows: [[Float16]], capacity: [Int]) {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try await engine.prefill(prefix, usePrefillFunction: false)
        let before = engine.kvCapacity
        try await engine.readProvisionally(read, outputs: ["hidden_states"])
        let rows = try (0..<read.count).map { try engine.provisionalLogits(row: $0) }
        try engine.keep(keep)
        var logits = [engine.logits()]
        let hidden = try engine.output("hidden_states", row: 0)
        for token in next {
            try await engine.step(token)
            logits.append(engine.logits())
        }
        return (logits, hidden, rows, [before, engine.kvCapacity])
    }

    private func discardRun(_ bundle: ModelBundle, prefix: [Int32], read: [Int32], next: [Int32]) async throws
        -> [[Float16]]
    {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try await engine.prefill(prefix, usePrefillFunction: false)
        try await engine.readProvisionally(read, outputs: ["hidden_states"])
        try engine.discard()
        var logits: [[Float16]] = []
        for token in next {
            try await engine.step(token)
            logits.append(engine.logits())
        }
        return logits
    }

    private func sequentialRun(_ bundle: ModelBundle, prefix: [Int32], next: [Int32]) async throws -> [[Float16]] {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try await engine.prefill(prefix, usePrefillFunction: false)
        var logits: [[Float16]] = []
        for token in next {
            try await engine.step(token)
            logits.append(engine.logits())
        }
        return logits
    }

    private func emulatedKeepRun(_ bundle: ModelBundle, prefix: [Int32], read: [Int32], keep: Int, next: [Int32])
        async throws -> (logits: [[Float16]], hidden: [Float16])
    {
        let engine = try await Engine(bundle: bundle)
        defer { engine.unload() }
        try await engine.prefill(prefix, usePrefillFunction: false)
        var rows: [[Float16]] = []
        var hidden: [Float16] = []
        var start = 0
        for length in engine.callLengths(from: prefix.count, count: read.count) {
            try await engine.readInOneCall(Array(read[start..<(start + length)]), outputs: ["hidden_states"])
            rows += try (0..<length).map { try engine.logits(row: $0) }
            if (start..<(start + length)).contains(keep - 1) {
                hidden = try engine.output("hidden_states", row: keep - 1 - start)
            }
            start += length
        }
        let kept = Array(prefix + read.prefix(keep))
        try engine.restore(Engine.Checkpoint(tokens: kept, fixedStates: [], logits: rows[keep - 1]))
        var logits = [engine.logits()]
        for token in next {
            try await engine.step(token)
            logits.append(engine.logits())
        }
        return (logits, hidden)
    }

    private static func probabilityError(_ a: [Float16], _ b: [Float16]) -> Double {
        func softmax(_ x: [Float16]) -> [Double] {
            let values = x.map(Double.init)
            let top = values.max() ?? 0
            let exps = values.map { Foundation.exp($0 - top) }
            let total = exps.reduce(0, +)
            return exps.map { $0 / total }
        }
        return zip(softmax(a), softmax(b)).reduce(0) { max($0, abs($1.0 - $1.1)) }
    }

    private static func number(_ value: Double) -> Any {
        value.isFinite ? value : String(describing: value)
    }

    private static func compare(_ base: [[Float16]], _ other: [[Float16]]) -> [String: Any] {
        let checks = zip(base, other).map { StateCheck(current: $0.0, reread: $0.1) }
        let errors = zip(base, other).map { probabilityError($0.0, $0.1) }
        let nonFinite = (base + other).reduce(0) { $0 + $1.count(where: { !$0.isFinite }) }
        let equalRows = zip(base, other).filter { $0.0.map(\.bitPattern) == $0.1.map(\.bitPattern) }.count
        return [
            "rows": base.count, "byte_equal": base.count == other.count && equalRows == base.count,
            "byte_equal_rows": equalRows,
            "contract_rule": base.count == other.count && checks.allSatisfy(\.passed)
                && errors.allSatisfy { $0 <= 0.03 } && nonFinite == 0,
            "top1_or_near_tie": checks.map(\.passed),
            "max_abs_diff": number(Double(checks.map(\.maxAbsDiff).max() ?? 0)),
            "max_probability_error": number(errors.max() ?? 0), "non_finite": nonFinite,
        ]
    }

    private static func compareHidden(_ base: [Float16], _ other: [Float16]) -> [String: Any] {
        let a = base.map(Double.init)
        let b = other.map(Double.init)
        let dot = zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        let norms = a.reduce(0) { $0 + $1 * $1 }.squareRoot() * b.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let cosine = norms > 0 ? dot / norms : 0
        let nonFinite = (base + other).count(where: { !$0.isFinite })
        return [
            "bit_equal": base.map(\.bitPattern) == other.map(\.bitPattern),
            "max_abs_diff": number(zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }), "cosine": number(cosine),
            "non_finite": nonFinite, "cosine_rule": a.count == b.count && cosine >= 0.999 && nonFinite == 0,
        ]
    }

    private static func judged(_ comparison: [String: Any], rule: String, hidden: [String: Any]? = nil)
        -> [String: Any]
    {
        var judged = comparison
        judged["rule"] = rule
        var passed =
            comparison[rule == "byte" ? "byte_equal" : "contract_rule"] as? Bool == true
            && comparison["non_finite"] as? Int == 0
        if let hidden {
            judged["hidden_states"] = hidden
            passed =
                passed && hidden[rule == "byte" ? "bit_equal" : "cosine_rule"] as? Bool == true
                && hidden["non_finite"] as? Int == 0
        }
        judged["passed"] = passed
        return judged
    }

    @Test(
        "On the first layers of Gemma 4 31B, provisional reads match runs of the same call shapes byte for byte when a repeat does and within the contract otherwise, and match runs that read one token at a time within the contract rule for different call shapes",
        .enabled(if: !provisionalBundlePath.isEmpty))
    func provisionalReadsOnTheAsset() async throws {
        let reportPath = try #require(
            ProcessInfo.processInfo.environment["COREAI_PROVISIONAL_REPORT"],
            "COREAI_PROVISIONAL_REPORT must name a new report file")
        try #require(
            !FileManager.default.fileExists(atPath: reportPath), "The report file already exists: \(reportPath)")
        let bundle = try ModelBundle(url: URL(filePath: provisionalBundlePath))
        try #require(bundle.sourceModelID == "google/gemma-4-31B-it")
        let tokens = try await provisionalTokens(bundle)
        let shortPrefix = Array(tokens[0..<24])
        let read = Array(tokens[24..<32])
        let next = Array(tokens[28..<31])
        let otherTail = Array(tokens[1..<5])
        try #require(Array(read[4...]) != otherTail)

        let first = try await keptRun(bundle, prefix: shortPrefix, read: read, keep: 4, next: next)
        let second = try await keptRun(bundle, prefix: shortPrefix, read: read, keep: 4, next: next)
        let tail = try await keptRun(
            bundle, prefix: shortPrefix, read: Array(read[..<4]) + otherTail, keep: 4, next: next)
        let repeated = Self.compare(first.logits, second.logits)
        let repeatedHidden = Self.compareHidden(first.hidden, second.hidden)
        let repeatsBitForBit = repeated["byte_equal"] as? Bool == true && repeatedHidden["bit_equal"] as? Bool == true
        let sameCalls = repeatsBitForBit ? "byte" : "contract-4"

        let discardPrefix = Array(tokens[0..<40])
        let discarded = try await discardRun(
            bundle, prefix: discardPrefix, read: Array(tokens[40..<48]), next: Array(tokens[40..<44]))
        let undisturbed = try await sequentialRun(bundle, prefix: discardPrefix, next: Array(tokens[40..<44]))

        let longPrefix = Array(tokens[0..<252])
        let grown = try await keptRun(
            bundle, prefix: longPrefix, read: Array(tokens[252..<260]), keep: 4, next: Array(tokens[256..<259]))
        let grownSequential = try await sequentialRun(bundle, prefix: longPrefix, next: Array(tokens[252..<259]))
        let grownEmulated = try await emulatedKeepRun(
            bundle, prefix: longPrefix, read: Array(tokens[252..<260]), keep: 4, next: Array(tokens[256..<259]))

        let rulePrefix = Array(tokens[0..<100])
        let split = try await keptRun(
            bundle, prefix: rulePrefix, read: Array(tokens[100..<108]), keep: 8, next: Array(tokens[108..<111]))
        let splitSequential = try await sequentialRun(bundle, prefix: rulePrefix, next: Array(tokens[100..<111]))
        let splitEmulated = try await emulatedKeepRun(
            bundle, prefix: rulePrefix, read: Array(tokens[100..<108]), keep: 8, next: Array(tokens[108..<111]))

        let comparisons: [String: [String: Any]] = [
            "repeat": Self.judged(repeated, rule: sameCalls, hidden: repeatedHidden),
            "tail": Self.judged(
                Self.compare(first.logits, tail.logits), rule: sameCalls,
                hidden: Self.compareHidden(first.hidden, tail.hidden)),
            "discard": Self.judged(Self.compare(undisturbed, discarded), rule: sameCalls),
            "capacity_same_calls": Self.judged(
                Self.compare(grownEmulated.logits, grown.logits), rule: sameCalls,
                hidden: Self.compareHidden(grownEmulated.hidden, grown.hidden)),
            "capacity_one_token_calls": Self.judged(
                Self.compare(Array(grownSequential[4...]), Array(grown.logits[1...])), rule: "contract-4"),
            "split_same_calls": Self.judged(
                Self.compare(splitEmulated.logits, split.logits), rule: sameCalls,
                hidden: Self.compareHidden(splitEmulated.hidden, split.hidden)),
            "split_rows_one_token_calls": Self.judged(
                Self.compare(Array(splitSequential[..<8]), split.rows), rule: "contract-4"),
            "split_continuation_one_token_calls": Self.judged(
                Self.compare(Array(splitSequential[8...]), Array(split.logits[1...])), rule: "contract-4"),
        ]
        let report: [String: Any] = [
            "bundle": bundle.name, "main_hash": bundle.mainHash ?? NSNull(), "token_count": tokens.count,
            "same_call_rule": sameCalls, "capacity_kv": grown.capacity, "comparisons": comparisons,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(filePath: reportPath), options: .withoutOverwriting)
        let passed = comparisons.mapValues { $0["passed"] as? Bool == true }.sorted { $0.key < $1.key }
        print("provisional same_call_rule=\(sameCalls) passed=\(passed)")
        #expect(grown.capacity == [256, 512])
        for (name, comparison) in comparisons {
            let rule = comparison["rule"] as? String ?? ""
            #expect(comparison["passed"] as? Bool == true, "\(name) did not pass by the \(rule) rule")
        }
    }
}
