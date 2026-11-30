import CryptoKit
import Foundation

@_spi(Verification) @testable import CoreAIBackend

struct EvaluationItem: Decodable, Equatable {
    enum Failure: Error, Equatable {
        case unreadable(line: Int)
        case duplicateID(String)
        case noTokens(String)
        case outsideVocabulary(String)
        case outsideBands(String)
        case maxNewTokens(String)
        case digest(String)
        case noItems
    }

    static let bands = [1...512, 513...2_048, 2_049...4_096, 4_097...16_896]

    let id: String
    let inputIds: [Int32]
    let inputSha256: String
    let maxNewTokens: Int

    static func band(_ tokens: Int) -> String? {
        bands.first { $0.contains(tokens) }.map { "\($0.lowerBound)-\($0.upperBound)" }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ data: Data, vocabulary: Int) throws(Failure) -> [Self] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var items: [Self] = []
        var ids: Set<String> = []
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() where !line.isEmpty {
            guard let item = try? decoder.decode(Self.self, from: line) else { throw .unreadable(line: index + 1) }
            guard ids.insert(item.id).inserted else { throw .duplicateID(item.id) }
            guard !item.inputIds.isEmpty else { throw .noTokens(item.id) }
            guard item.inputIds.allSatisfy({ $0 >= 0 && Int($0) < vocabulary }) else {
                throw .outsideVocabulary(item.id)
            }
            guard band(item.inputIds.count) != nil else { throw .outsideBands(item.id) }
            guard item.maxNewTokens > 0 else { throw .maxNewTokens(item.id) }
            guard digest(Data(item.inputIds.map(String.init).joined(separator: ",").utf8)) == item.inputSha256 else {
                throw .digest(item.id)
            }
            items.append(item)
        }
        guard !items.isEmpty else { throw .noItems }
        return items.sorted { ($0.inputIds.count, $0.id) < ($1.inputIds.count, $1.id) }
    }
}

struct ItemComparison: Equatable {
    struct Largest: Equatable {
        let value: Float
        let position: Int
        let ranks: [Int]
        let logits: [Float]
    }

    var positions = 0
    var maxError = 0.0
    var errorSum = 0.0
    var nearTieSwaps = 0
    var mismatches = 0
    var firstMismatch: Int?
    var nonFinite = 0
    var chosenNotTop = 0
    var firstChosenNotTop: Int?
    var largest: Largest?
    var sampled = false
    var replayMismatches = 0
    var firstReplayMismatch: Int?
    var sequentialChoiceDiffers = 0
    var firstSequentialChoiceDiffers: Int?

    mutating func add(
        sequential: [Float16], speculative: [Float16], token: Int32, drawn: (replay: Int32?, sequentialChoice: Int32?)
    ) {
        sampled = true
        if drawn.replay != token {
            replayMismatches += 1
            firstReplayMismatch = firstReplayMismatch ?? positions
        }
        if let choice = drawn.sequentialChoice, choice != token {
            sequentialChoiceDiffers += 1
            firstSequentialChoiceDiffers = firstSequentialChoiceDiffers ?? positions
        }
        add(sequential: sequential, speculative: speculative, token: token)
    }

    mutating func add(sequential: [Float16], speculative: [Float16], token: Int32) {
        let check = StateCheck(current: sequential, reread: speculative)
        let error = ModelIntegrationTests.probabilityError(sequential, speculative)
        maxError = max(maxError, error)
        errorSum += error
        nonFinite += sequential.count { !$0.isFinite } + speculative.count { !$0.isFinite }
        if check.currentTop != (sampled ? check.rereadTop : Int(token)) {
            if check.passed {
                nearTieSwaps += 1
            } else {
                mismatches += 1
                firstMismatch = firstMismatch ?? positions
            }
        }
        if check.rereadTop != Int(token) {
            chosenNotTop += 1
            firstChosenNotTop = firstChosenNotTop ?? positions
        }
        var diff: Float = 0
        var index = 0
        for offset in sequential.indices {
            let value = abs(Float(sequential[offset]) - Float(speculative[offset]))
            if value > diff { (diff, index) = (value, offset) }
        }
        if diff > largest?.value ?? -1 {
            let rows = [sequential, speculative]
            largest = Largest(
                value: diff, position: positions, ranks: rows.map { row in 1 + row.count { $0 > row[index] } },
                logits: rows.map { Float($0[index]) })
        }
        positions += 1
    }
}

struct ItemOutcome {
    let band: String
    let outputTokens: Int
    let error: String?
    let comparison: ItemComparison

    var passed: Bool {
        error == nil && comparison.positions > 0 && comparison.positions == outputTokens && comparison.nonFinite == 0
            && comparison.maxError <= BandVerdict.errorLimit && comparison.mismatches == 0
            && (comparison.sampled ? comparison.replayMismatches == 0 : comparison.chosenNotTop == 0)
    }
}

struct BandVerdict: Equatable {
    static let errorLimit = 0.03
    static let meanLimit = 0.01

    var items = 0
    var failedItems = 0
    var errors = 0
    var positions = 0
    var errorSum = 0.0
    var maxError = 0.0
    var nonFinite = 0
    var nearTieSwaps = 0
    var mismatches = 0
    var chosenNotTop = 0
    var replayMismatches = 0
    var sequentialChoiceDiffers = 0

    var meanError: Double? { positions > 0 ? errorSum / Double(positions) : nil }
    var passed: Bool { failedItems == 0 && meanError.map { $0 <= Self.meanLimit } == true }

    mutating func add(_ outcome: ItemOutcome) {
        let comparison = outcome.comparison
        items += 1
        failedItems += outcome.passed ? 0 : 1
        errors += outcome.error == nil ? 0 : 1
        positions += comparison.positions
        errorSum += comparison.errorSum
        maxError = max(maxError, comparison.maxError)
        nonFinite += comparison.nonFinite
        nearTieSwaps += comparison.nearTieSwaps
        mismatches += comparison.mismatches
        chosenNotTop += comparison.chosenNotTop
        replayMismatches += comparison.replayMismatches
        sequentialChoiceDiffers += comparison.sequentialChoiceDiffers
    }

    static func judge(_ outcomes: [ItemOutcome]) -> [String: Self] {
        var bands: [String: Self] = [:]
        for outcome in outcomes { bands[outcome.band, default: Self()].add(outcome) }
        return bands
    }

    static func passed(_ bands: [String: Self]) -> Bool {
        !bands.isEmpty && bands.values.allSatisfy(\.passed)
    }
}

struct SamplingSetting {
    static let topK = 64
    static let topP = 0.95
    static let temperature: Float = 1

    let seed: UInt64

    func itemSeed(_ index: Int) -> UInt64 { seed &+ UInt64(index) }

    func sampler(item index: Int) -> Sampler {
        Sampler(mode: .topKThenTopP(Self.topK, Self.topP), temperature: Self.temperature, seed: itemSeed(index))
    }
}

struct ItemChooser {
    var sampler: Sampler
    var finite = true

    init(_ setting: SamplingSetting, item: Int) {
        sampler = setting.sampler(item: item)
    }

    mutating func next(_ logits: UnsafeBufferPointer<Float16>) -> Int32 {
        finite = finite && logits.allSatisfy(\.isFinite)
        guard finite else {
            return Int32(logits.indices.filter { logits[$0].isFinite }.max { logits[$0] < logits[$1] } ?? 0)
        }
        return sampler.next(logits)
    }
}

struct ItemSamplers {
    var replay: Sampler
    var sequentialChoice: Sampler
    var finite = true

    init(_ setting: SamplingSetting, item: Int) {
        replay = setting.sampler(item: item)
        sequentialChoice = setting.sampler(item: item)
    }

    mutating func draw(sequential: [Float16], speculative: [Float16]) -> (replay: Int32?, sequentialChoice: Int32?) {
        finite = finite && sequential.allSatisfy(\.isFinite) && speculative.allSatisfy(\.isFinite)
        guard finite else { return (nil, nil) }
        return (
            speculative.withUnsafeBufferPointer { replay.next($0) },
            sequential.withUnsafeBufferPointer { sequentialChoice.next($0) }
        )
    }
}
