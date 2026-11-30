import Foundation

@_spi(Verification) @testable import CoreAIBackend

struct PerformancePlan {
    enum Failure: Error, Equatable {
        case version(plan: String, inputs: String)
        case duplicate(String)
        case missing([String])
        case unexpected([String])
        case digest(String)
        case length(String)
        case unpinned(String)
        case pin(String)
    }

    struct Constants: Decodable {
        let version: String
        let document: String
        let seed: UInt64
        let lengths: [Int]
        let maxNewTokens: Int
    }

    struct Fixed: Decodable {
        struct Item: Decodable {
            let id: String
            let inputSha256: String
            let length: Int
            let tokenCount: Int
        }

        let planVersion: String
        let items: [Item]
    }

    struct Slot: Equatable {
        let length: Int
        let position: Int
        let input: String
    }

    static let primaryLength = 4_096
    static let shift = 3

    let constants: Constants
    let fixed: Fixed
    let sha256: String

    init(constants: Constants, fixed: Fixed, document: Data) throws(Failure) {
        guard constants.version == fixed.planVersion else {
            throw .version(plan: constants.version, inputs: fixed.planVersion)
        }
        self.constants = constants
        self.fixed = fixed
        sha256 = EvaluationItem.digest(document)
    }

    static func load(repository: URL) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let files = try ["performance-plan.json", "sets/performance.json"].map { name in
            let path = "Tools/LLMEvaluation/\(name)"
            return (path: path, data: try Data(contentsOf: repository.appending(path: path)))
        }
        let constants = try decoder.decode(Constants.self, from: files[0].data)
        let document = try Data(contentsOf: repository.appending(path: constants.document))
        try checkPins(document: document, files: files)
        return try Self(
            constants: constants, fixed: decoder.decode(Fixed.self, from: files[1].data), document: document)
    }

    static func checkPins(document: Data, files: [(path: String, data: Data)]) throws(Failure) {
        let lines = String(decoding: document, as: UTF8.self).split(separator: "\n")
        for file in files {
            let row = "| `\(file.path)` | `"
            guard let line = lines.first(where: { $0.hasPrefix(row) }) else { throw .unpinned(file.path) }
            guard line == "\(row)\(EvaluationItem.digest(file.data))` |" else { throw .pin(file.path) }
        }
    }

    static func digest(_ ids: [Int32]) -> String {
        EvaluationItem.digest(Data(ids.map(String.init).joined(separator: ",").utf8))
    }

    static func rotated(_ order: [String], round: Int) -> [String] {
        let start = shift * (round - 1) % order.count
        return Array(order[start...] + order[..<start])
    }

    func base(_ length: Int) -> [String] {
        fixed.items.filter { $0.length == length }.map(\.id)
    }

    func schedule(round: Int, sampling: Bool) -> [Slot] {
        guard round > 0 else {
            return [Slot(length: Self.primaryLength, position: 1, input: base(Self.primaryLength)[0])]
        }
        return (sampling ? [Self.primaryLength] : constants.lengths.sorted()).flatMap { length in
            let order = Self.rotated(base(length), round: round)
            return [Slot(length: length, position: 0, input: order[0])]
                + order.indices.map { Slot(length: length, position: $0 + 1, input: order[$0]) }
        }
    }

    func check(_ items: [EvaluationItem]) throws(Failure) -> [String: [Int32]] {
        var inputs: [String: [Int32]] = [:]
        for item in items {
            guard inputs.updateValue(item.inputIds, forKey: item.id) == nil else { throw .duplicate(item.id) }
        }
        let expected = fixed.items.map(\.id)
        let missing = expected.filter { inputs[$0] == nil }
        guard missing.isEmpty else { throw .missing(missing) }
        let unexpected = inputs.keys.filter { !expected.contains($0) }.sorted()
        guard unexpected.isEmpty else { throw .unexpected(unexpected) }
        for item in fixed.items {
            let ids = inputs[item.id] ?? []
            guard Self.digest(ids) == item.inputSha256 else { throw .digest(item.id) }
            guard ids.count == item.length, ids.count == item.tokenCount else { throw .length(item.id) }
        }
        return inputs
    }
}

struct ConversationLog {
    struct Times: Equatable {
        var prefill: Double?
        var ttft: Double?
        var decode: Double?
        var total: Double?
    }

    struct FirstStop: Equatable {
        let position: Int
        let seconds: Double
        let tokensAfter: Int
        let roundsAfter: Int?
        let draftedAfter: Int?
        let acceptedAfter: Int?
    }

    struct Round: Equatable {
        let confirmed: Int
        let drafted: Int
        let accepted: Int
    }

    var capacityStart = 0
    var capacityEnd = 0
    var prefill: Duration?
    var tokens: [Int32] = []
    var confirmed: [Duration] = []
    var calls: [(confirmed: Int, drafts: [Int32])] = []
    var speculation: SpeculativeGeneration?
    var steps: (count: Int, seconds: Double)?
    var error: String?

    var rounds: [Round] {
        calls.map { call in
            Round(
                confirmed: call.confirmed, drafted: call.drafts.count,
                accepted: zip(call.drafts, tokens.dropFirst(call.confirmed)).prefix { $0.0 == $0.1 }.count)
        }
    }

    var roundsDiffer: String? {
        guard let run = speculation else { return nil }
        let rounds = rounds
        let counted = (rounds.count, rounds.reduce(0) { $0 + $1.drafted }, rounds.reduce(0) { $0 + $1.accepted })
        let loop = (run.rounds, run.draftedTokens, run.acceptedTokens)
        return counted == loop
            ? nil : "The rounds, drafts and acceptances counted by the test \(counted) differ from the loop \(loop)"
    }

    mutating func confirm(_ token: Int32, at time: Duration) {
        tokens.append(token)
        confirmed.append(time)
    }

    func times(outputTokens count: Int) -> Times {
        let last = confirmed.count >= count ? confirmed[count - 1] : nil
        return Times(
            prefill: prefill.map { $0 / .seconds(1) }, ttft: confirmed.first.map { $0 / .seconds(1) },
            decode: last.map { ($0 - confirmed[0]) / .seconds(1) / Double(count - 1) },
            total: last.map { $0 / .seconds(1) })
    }

    func firstStop(_ stops: Set<Int32>, speculative: Bool) -> FirstStop? {
        guard let position = tokens.firstIndex(where: stops.contains) else { return nil }
        let after = rounds.filter { $0.confirmed > position }
        return FirstStop(
            position: position, seconds: confirmed[position] / .seconds(1), tokensAfter: tokens.count - position - 1,
            roundsAfter: speculative ? after.count : nil,
            draftedAfter: speculative ? after.reduce(0) { $0 + $1.drafted } : nil,
            acceptedAfter: speculative ? after.reduce(0) { $0 + $1.accepted } : nil)
    }
}

struct PerformanceProcess {
    let plan: PerformancePlan
    let mainHash: String
    let drafterHash: String?
    let draftCount: Int
    let sampling: Bool
    let round: Int

    static func null(_ value: Any?) -> Any { value ?? NSNull() }

    static func line(_ row: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) + Data("\n".utf8)
    }

    static func load(_ stats: Engine.LoadStats) -> [String: Any] {
        ["cached": stats.cached, "specialize_seconds": stats.specializeSeconds, "total_seconds": stats.totalSeconds]
    }

    static func unplannedLoads(_ loads: [(asset: String, stats: Engine.LoadStats)], cold: Bool) -> [String] {
        loads.compactMap { load in
            let state = load.stats.cached ? "hit" : load.stats.cacheQueryError == nil ? "miss" : "query error"
            return state == (cold ? "miss" : "hit") ? nil : "\(load.asset): \(state)"
        }
    }

    var common: [String: Any] {
        [
            "plan_version": plan.constants.version, "plan_sha256": plan.sha256,
            "configuration": [
                "main_hash": mainHash, "drafter_hash": Self.null(drafterHash), "draft_count": draftCount,
            ],
            "mode": sampling ? "sampling" : "greedy", "seed": Self.null(sampling ? plan.constants.seed : nil),
            "round": round,
        ]
    }

    func conversation(_ slot: PerformancePlan.Slot, input: [Int32], log: ConversationLog) -> [String: Any] {
        let times = log.times(outputTokens: plan.constants.maxNewTokens)
        let stop = log.firstStop(SpeculationEvaluationTests.stopTokens, speculative: drafterHash != nil)
        return common.merging(
            [
                "record": "conversation", "position": slot.position, "discarded": slot.position == 0,
                "input_id": slot.input, "input_sha256": PerformancePlan.digest(input), "input_tokens": input.count,
                "output_tokens": log.tokens.count, "output_sha256": PerformancePlan.digest(log.tokens),
                "kv_capacity_start": log.capacityStart, "kv_capacity_end": log.capacityEnd,
                "prefill_seconds": Self.null(times.prefill), "ttft_seconds": Self.null(times.ttft),
                "decode_seconds_per_token": Self.null(times.decode), "total_seconds": Self.null(times.total),
                "first_stop": Self.null(
                    stop.map { stop -> [String: Any] in
                        [
                            "position": stop.position, "seconds": stop.seconds, "tokens_after": stop.tokensAfter,
                            "rounds_after": Self.null(stop.roundsAfter), "drafted_after": Self.null(stop.draftedAfter),
                            "accepted_after": Self.null(stop.acceptedAfter),
                        ]
                    }),
                "speculation": Self.null(log.speculation.map(ModelIntegrationTests.record)),
                "steps": Self.null(log.steps.map { ["count": $0.count, "seconds": $0.seconds] }),
                "error": Self.null(log.error ?? log.roundsDiffer),
            ]
        ) { $1 }
    }

    func process(
        environment: [String: String], sampler: String?, loads: [String: Any], memory: [String: Any]
    ) -> [String: Any] {
        common.merging(environment) { $1 }.merging(
            ["record": "process", "cold": round == 0, "sampler": Self.null(sampler), "loads": loads, "memory": memory]
        ) { $1 }
    }
}
