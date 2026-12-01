import Foundation
import Testing

@testable import CoreAIBackend

@Suite struct SpeculationItemsTests {
    static let digests = [
        "5,6": "e96f71a6079688ae6f7063cb93d59d5d80d15287032b2b777d77c0f6e15452e2",
        "7,8,9": "57a770bf9f606fd425994d412b11428dd9ce3306e14491df578d1d5298762246",
        "1,2": "17f8af97ad4a7f7639a4c9171d5185cbafb85462877a4746c21bdb0a4f940ca0",
        "": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "1": "6b86b273ff34fce19d6b804eff5a3f5747ada4eaa22f1d49c01e52ddb7875b4b",
        "-1": "1bad6b8cf97131fceab8543e81f7757195fbb1d36b376ee994ad1cf17699c464",
        "10": "4a44dc15364204a80fe80e9039455cc1608281820fe2b24f1e5233ade6af1dd5",
        "16897 ones": "f180bc7da20e2ad0909ec6fac476d2d1614baf487c48a41037b22a8f48c82a4c",
    ]

    static func line(_ id: String, _ ids: String, digest: String? = nil, limit: String = "1") -> String {
        #"{"id":"\#(id)","input_ids":[\#(ids)],"input_sha256":"\#(digest ?? digests[ids] ?? "")","max_new_tokens":\#(limit)}"#
    }

    enum Refusal: CaseIterable, Sendable, CustomTestStringConvertible {
        case unreadable, notAnArray, duplicate, noTokens, negativeID, vocabularySize, outsideBands, zeroLimit
        case negativeLimit, digest, noRecords, blankLines

        var testDescription: String { String(describing: self) }

        var text: String {
            switch self {
            case .unreadable: line("a", "1") + "\n" + #"{"id":"b","input_ids":[1]"#
            case .notAnArray: line("a", "1").replacingOccurrences(of: "[1]", with: #""1""#)
            case .duplicate: line("a", "1") + "\n" + line("a", "1,2")
            case .noTokens: line("a", "")
            case .negativeID: line("a", "-1")
            case .vocabularySize: line("a", "10")
            case .outsideBands:
                line(
                    "a", Array(repeating: "1", count: 16_897).joined(separator: ","),
                    digest: digests["16897 ones"])
            case .zeroLimit: line("a", "1", limit: "0")
            case .negativeLimit: line("a", "1", limit: "-1")
            case .digest: line("a", "1,3", digest: digests["1,2"])
            case .noRecords: ""
            case .blankLines: "\n\n"
            }
        }

        var failure: EvaluationItem.Failure {
            switch self {
            case .unreadable: .unreadable(line: 2)
            case .notAnArray: .unreadable(line: 1)
            case .duplicate: .duplicateID("a")
            case .noTokens: .noTokens("a")
            case .negativeID, .vocabularySize: .outsideVocabulary("a")
            case .outsideBands: .outsideBands("a")
            case .zeroLimit, .negativeLimit: .maxNewTokens("a")
            case .digest: .digest("a")
            case .noRecords, .blankLines: .noItems
            }
        }
    }

    @Test("Input records are read with their fields and ordered by input length and then by id")
    func recordsAreReadAndOrdered() throws {
        let text = [
            Self.line("b", "5,6", limit: "3"), "", Self.line("a", "7,8,9"), Self.line("c", "1,2", limit: "2"),
        ]
        let items = try EvaluationItem.read(Data((text.joined(separator: "\n") + "\n").utf8), vocabulary: 10)
        let expected = [
            EvaluationItem(id: "b", inputIds: [5, 6], inputSha256: Self.digests["5,6"] ?? "", maxNewTokens: 3),
            EvaluationItem(id: "c", inputIds: [1, 2], inputSha256: Self.digests["1,2"] ?? "", maxNewTokens: 2),
            EvaluationItem(id: "a", inputIds: [7, 8, 9], inputSha256: Self.digests["7,8,9"] ?? "", maxNewTokens: 1),
        ]
        #expect(items == expected)
    }

    @Test("Input records are refused for each fault", arguments: Refusal.allCases)
    func recordsAreRefused(_ refusal: Refusal) {
        #expect(throws: refusal.failure) { try EvaluationItem.read(Data(refusal.text.utf8), vocabulary: 10) }
    }

    @Test(
        "Input lengths fall into the contract bands at their boundaries",
        arguments: [
            (1, "1-512"), (512, "1-512"), (513, "513-2048"), (2_048, "513-2048"), (2_049, "2049-4096"),
            (4_096, "2049-4096"), (4_097, "4097-16896"), (16_896, "4097-16896"), (16_897, nil), (0, nil),
        ] as [(Int, String?)])
    func bandsFollowTheBoundaries(tokens: Int, band: String?) {
        #expect(EvaluationItem.band(tokens) == band)
    }

    typealias Position = (sequential: [Float16], speculative: [Float16], token: Int32)

    static let same: Position = ([2, 0, -2], [2, 0, -2], 0)
    static let nearTie: Position = ([1.001953125, 1, -8], [1, 1.001953125, -8], 1)
    static let mismatch: Position = ([0.001953125, 0, -8], [0, 0.001953125, -8], 1)
    static let belowLimit: Position = ([0.1220703125, 0, -8], [0, -0.001953125, -8], 0)
    static let aboveLimit: Position = ([0.12213134765625, 0, -8], [0, -0.001953125, -8], 0)
    static let belowMean: Position = ([0.04193115234375, 0, -8], [0, -0.001953125, -8], 0)
    static let aboveMean: Position = ([0.041961669921875, 0, -8], [0, -0.001953125, -8], 0)
    static let nonFinite: Position = ([1, 0, -8], [1, 0, -.infinity], 0)
    static let nonFiniteSequential: Position = ([1, 0, -.infinity], [1, 0, -8], 0)
    static let notTop: Position = ([0, 0.001953125, -8], [0.001953125, 0, -8], 1)
    static let smallDiff: Position = ([8, 0, -2], [8, 0.5, -2], 0)
    static let rankChange: Position = ([8, 0, -2], [8, -3, -1], 0)

    static func compare(_ positions: [Position]) -> ItemComparison {
        var comparison = ItemComparison()
        for position in positions {
            comparison.add(sequential: position.sequential, speculative: position.speculative, token: position.token)
        }
        return comparison
    }

    static func close(_ value: Double, _ expected: Double) -> Bool {
        abs(value - expected) < 1e-12
    }

    @Test("Each position is classified and measured as the hand-computed values give")
    func positionsAreClassified() {
        let same = Self.compare([Self.same])
        #expect(same.positions == 1 && same.maxError == 0 && same.errorSum == 0)
        #expect(same.nearTieSwaps == 0 && same.mismatches == 0 && same.nonFinite == 0 && same.chosenNotTop == 0)
        #expect(same.largest == ItemComparison.Largest(value: 0, position: 0, ranks: [1, 1], logits: [2, 2]))
        #expect(Self.compare([Self.same, Self.same]).largest?.position == 0)

        let nearTie = Self.compare([Self.nearTie, Self.same])
        #expect(nearTie.positions == 2 && nearTie.nearTieSwaps == 1 && nearTie.mismatches == 0)
        #expect(nearTie.chosenNotTop == 0 && Self.close(nearTie.maxError, 0.0009765019934421804))
        #expect(Self.close(nearTie.errorSum, 0.0009765019934421804))

        let mismatch = Self.compare([Self.same, Self.mismatch, Self.mismatch])
        #expect(mismatch.mismatches == 2 && mismatch.firstMismatch == 1 && mismatch.nearTieSwaps == 0)
        #expect(mismatch.chosenNotTop == 0 && Self.close(mismatch.maxError, 0.0009763985768770911))

        let aboveLimit = Self.compare([Self.aboveLimit])
        #expect(aboveLimit.mismatches == 0 && aboveLimit.nearTieSwaps == 0 && aboveLimit.chosenNotTop == 0)
        #expect(Self.close(aboveLimit.maxError, 0.030007134752328746))
        #expect(Self.close(Self.compare([Self.belowLimit]).maxError, 0.02999193238361697))

        let nonFinite = Self.compare([Self.nonFinite, Self.nonFiniteSequential])
        #expect(nonFinite.nonFinite == 2 && Self.close(nonFinite.maxError, 9.021165708731927e-05))

        let notTop = Self.compare([Self.same, Self.notTop, Self.notTop])
        #expect(notTop.chosenNotTop == 2 && notTop.firstChosenNotTop == 1)
        #expect(notTop.mismatches == 0 && notTop.nearTieSwaps == 0)
        #expect(Self.close(notTop.maxError, 0.0009763985768770911))

        let ranks = Self.compare([Self.smallDiff, Self.rankChange])
        #expect(ranks.positions == 2 && Self.close(ranks.errorSum, 0.000536054194805311))
        #expect(Self.close(ranks.maxError, 0.00031863555037284235))
        #expect(ranks.largest == ItemComparison.Largest(value: 3, position: 1, ranks: [2, 3], logits: [0, -3]))
    }

    enum Scenario: CaseIterable, Sendable, CustomTestStringConvertible {
        case agreeing, mismatch, itemLimit, bandLimit, nonFinite, failedItem, incomplete, notRun, notTop

        var testDescription: String { String(describing: self) }

        var outcomes: [ItemOutcome] {
            typealias Rows = SpeculationItemsTests
            func item(_ band: String, _ positions: [Position], outputs: Int? = nil, error: String? = nil) -> ItemOutcome
            {
                ItemOutcome(
                    band: band, outputTokens: outputs ?? positions.count, error: error,
                    comparison: Rows.compare(positions))
            }
            let same = item("1-512", [Rows.same])
            switch self {
            case .agreeing:
                return [
                    item("1-512", [Rows.nearTie]), same, item("2049-4096", [Rows.smallDiff, Rows.rankChange]),
                ]
            case .mismatch: return [same, item("1-512", [Rows.mismatch])]
            case .itemLimit:
                return [
                    item("1-512", [Rows.belowLimit, Rows.same, Rows.same]),
                    item("1-512", [Rows.aboveLimit, Rows.same, Rows.same]),
                ]
            case .bandLimit: return [item("513-2048", [Rows.belowMean]), item("2049-4096", [Rows.aboveMean])]
            case .nonFinite: return [same, item("1-512", [Rows.nonFinite])]
            case .failedItem: return [same, item("1-512", [Rows.same], error: "The drafter threw")]
            case .incomplete: return [same, item("1-512", [Rows.same], outputs: 2)]
            case .notRun: return [same, item("1-512", [], outputs: 0)]
            case .notTop: return [same, item("1-512", [Rows.notTop])]
            }
        }

        var itemsPass: [Bool] {
            switch self {
            case .agreeing: [true, true, true]
            case .bandLimit: [true, true]
            default: [true, false]
            }
        }

        var bandsPass: [String: Bool] {
            switch self {
            case .agreeing: ["1-512": true, "2049-4096": true]
            case .bandLimit: ["513-2048": true, "2049-4096": false]
            default: ["1-512": false]
            }
        }
    }

    @Test("Items, bands and the run are judged by the fixed rules", arguments: Scenario.allCases)
    func runsAreJudged(_ scenario: Scenario) {
        let outcomes = scenario.outcomes
        let bands = BandVerdict.judge(outcomes)
        #expect(outcomes.map(\.passed) == scenario.itemsPass)
        #expect(bands.mapValues(\.passed) == scenario.bandsPass)
        #expect(BandVerdict.passed(bands) == (scenario == .agreeing))
    }

    @Test("Band values are the sums, maxima and means of their items")
    func bandValuesFollowTheItems() {
        let agreeing = BandVerdict.judge(Scenario.agreeing.outcomes)
        let first = agreeing["1-512"]
        #expect(first?.items == 2 && first?.failedItems == 0 && first?.errors == 0 && first?.positions == 2)
        #expect(first?.nearTieSwaps == 1 && first?.mismatches == 0 && first?.nonFinite == 0 && first?.chosenNotTop == 0)
        #expect(first.map { Self.close($0.maxError, 0.0009765019934421804) } == true)
        #expect(first?.meanError.map { Self.close($0, 0.0004882509967210902) } == true)
        #expect(agreeing["2049-4096"]?.meanError.map { Self.close($0, 0.0002680270974026555) } == true)
        #expect(agreeing["513-2048"] == nil && agreeing["4097-16896"] == nil)

        let mean = BandVerdict.judge(Scenario.bandLimit.outcomes)["2049-4096"]
        #expect(mean?.positions == 1 && mean?.failedItems == 0)
        #expect(mean.map { Self.close($0.maxError, 0.01000079782290142) } == true)
        #expect(mean?.meanError.map { Self.close($0, 0.01000079782290142) } == true)

        let failed = BandVerdict.judge(Scenario.failedItem.outcomes)["1-512"]
        #expect(failed?.items == 2 && failed?.failedItems == 1 && failed?.errors == 1 && failed?.positions == 2)
        #expect(BandVerdict.judge([]).isEmpty && !BandVerdict.passed([:]))
    }

    typealias Sampled = (sequential: [Float16], speculative: [Float16], token: Int32, replay: Int32, choice: Int32)

    static let sampledSame: Sampled = ([2, 0, -2], [2, 0, -2], 1, 1, 1)
    static let sampledNearTie: Sampled = (nearTie.sequential, nearTie.speculative, 0, 0, 1)
    static let sampledMismatch: Sampled = (mismatch.sequential, mismatch.speculative, 0, 0, 1)
    static let replayMismatch: Sampled = ([2, 0, -2], [2, 0, -2], 0, 1, 0)
    static let choiceDiffers: Sampled = ([2, 0, -2], [2, 0, -2], 0, 0, 1)
    static let even: [Float16] = [0, 0, -30]

    static func sample(_ positions: [Sampled]) -> ItemComparison {
        var comparison = ItemComparison()
        for position in positions {
            comparison.add(
                sequential: position.sequential, speculative: position.speculative, token: position.token,
                drawn: (position.replay, position.choice))
        }
        return comparison
    }

    @Test(
        "Each sampled position compares the top-1 tokens of both rows and counts the drawn tokens that differ from the decided one"
    )
    func sampledPositionsAreClassified() {
        let sampled = Self.sample([
            Self.sampledSame, Self.sampledNearTie, Self.sampledMismatch, Self.replayMismatch, Self.choiceDiffers,
            Self.replayMismatch, Self.sampledSame,
        ])
        #expect(sampled.sampled && sampled.positions == 7 && sampled.nonFinite == 0)
        #expect(sampled.nearTieSwaps == 1 && sampled.mismatches == 1 && sampled.firstMismatch == 2)
        #expect(sampled.chosenNotTop == 4 && sampled.firstChosenNotTop == 0)
        #expect(sampled.replayMismatches == 2 && sampled.firstReplayMismatch == 3)
        #expect(sampled.sequentialChoiceDiffers == 3 && sampled.firstSequentialChoiceDiffers == 1)
        #expect(Self.close(sampled.maxError, 0.0009765019934421804))
        #expect(Self.close(sampled.errorSum, 0.0009765019934421804 + 0.0009763985768770911))

        let greedy = Self.compare([
            ([2, 0, -2], [2, 0, -2], 1), (Self.nearTie.sequential, Self.nearTie.speculative, 0),
            (Self.mismatch.sequential, Self.mismatch.speculative, 0),
        ])
        #expect(!greedy.sampled && greedy.nearTieSwaps == 1 && greedy.mismatches == 0 && greedy.chosenNotTop == 3)
        #expect(greedy.replayMismatches == 0 && greedy.firstReplayMismatch == nil)
        #expect(greedy.sequentialChoiceDiffers == 0 && greedy.firstSequentialChoiceDiffers == nil)
    }

    @Test(
        "A sampled item passes with decided tokens that are not the top-1 tokens and fails on a top-1 mismatch or a replay mismatch"
    )
    func sampledItemsAreJudged() {
        func item(_ positions: [Sampled], band: String = "1-512") -> ItemOutcome {
            ItemOutcome(band: band, outputTokens: positions.count, error: nil, comparison: Self.sample(positions))
        }
        let agreeing = item([Self.sampledSame, Self.sampledNearTie, Self.choiceDiffers])
        let greedy = ItemOutcome(
            band: "1-512", outputTokens: 1, error: nil, comparison: Self.compare([([2, 0, -2], [2, 0, -2], 1)]))
        #expect(agreeing.passed && !greedy.passed)
        #expect(!item([Self.sampledSame, Self.sampledMismatch]).passed)
        #expect(!item([Self.sampledSame, Self.replayMismatch]).passed)
        #expect(!ItemOutcome(band: "1-512", outputTokens: 4, error: nil, comparison: agreeing.comparison).passed)

        let replay = item([Self.replayMismatch, Self.choiceDiffers], band: "2049-4096")
        let bands = BandVerdict.judge([replay, agreeing])
        #expect(bands.mapValues(\.passed) == ["1-512": true, "2049-4096": false] && !BandVerdict.passed(bands))
        var total = BandVerdict()
        for outcome in [replay, agreeing] { total.add(outcome) }
        #expect(total.items == 2 && total.failedItems == 1 && total.positions == 5 && total.mismatches == 0)
        #expect(total.replayMismatches == 1 && total.sequentialChoiceDiffers == 3)
        #expect(total.chosenNotTop == 2 && total.nearTieSwaps == 1)
    }

    @Test(
        "The item samplers use the distribution defaults with the item seed and replay the tokens that a sampler with that seed chose"
    )
    func itemSamplersReplayTheChosenTokens() {
        let setting = SamplingSetting(seed: 20_261_130)
        #expect(setting.itemSeed(0) == 20_261_130 && setting.itemSeed(87) == 20_261_217)
        #expect(SamplingSetting(seed: .max).itemSeed(2) == 1)
        var chooser = setting.sampler(item: 5)
        var samplers = ItemSamplers(setting, item: 5)
        for sampler in [chooser, samplers.replay, samplers.sequentialChoice] {
            #expect(sampler.mode == .topKThenTopP(64, 0.95) && sampler.temperature == 1)
            #expect(sampler.random.state == 20_261_135)
        }
        let rows = Array(
            repeating: [
                (Self.even, Self.even), (Self.nearTie.sequential, Self.nearTie.speculative), (Self.even, Self.even),
                (Self.mismatch.sequential, Self.mismatch.speculative),
            ], count: 3
        ).flatMap { $0 }
        let tokens = rows.map { row in row.1.withUnsafeBufferPointer { chooser.next($0) } }
        var comparison = ItemComparison()
        var changed = ItemComparison()
        for (position, (row, token)) in zip(rows, tokens).enumerated() {
            let drawn = samplers.draw(sequential: row.0, speculative: row.1)
            comparison.add(sequential: row.0, speculative: row.1, token: token, drawn: drawn)
            changed.add(sequential: row.0, speculative: row.1, token: position == 4 ? 1 - token : token, drawn: drawn)
        }
        #expect(comparison.sampled && comparison.positions == 12)
        #expect(comparison.replayMismatches == 0 && comparison.firstReplayMismatch == nil)
        #expect(comparison.sequentialChoiceDiffers == 6 && comparison.firstSequentialChoiceDiffers == 1)
        #expect(comparison.nearTieSwaps == 3 && comparison.mismatches == 3 && comparison.firstMismatch == 3)
        #expect(changed.replayMismatches == 1 && changed.firstReplayMismatch == 4)
        #expect(samplers.replay.random.state == chooser.random.state)
        #expect(samplers.sequentialChoice.random.state == chooser.random.state)
    }

    static let nonFiniteRows: [[Float16]] = [
        [.nan, .nan, .nan], [-.infinity, -.infinity, -.infinity], [.nan, 1, .infinity],
    ]

    @Test(
        "The item chooser samples as a new sampler of the item does until a row has a non-finite value and from that row on returns the top finite token without sampling"
    )
    func chooserStopsSamplingAtANonFiniteRow() {
        let setting = SamplingSetting(seed: 20_261_130)
        let finite = Array(repeating: [Self.even, Self.nearTie.speculative, Self.mismatch.speculative], count: 4)
            .flatMap { $0 }
        var plain = setting.sampler(item: 3)
        var chooser = ItemChooser(setting, item: 3)
        let expected = finite.map { row in row.withUnsafeBufferPointer { plain.next($0) } }
        #expect(finite.map { row in row.withUnsafeBufferPointer { chooser.next($0) } } == expected)
        #expect(chooser.finite && chooser.sampler.random.state == plain.random.state)

        var two = setting.sampler(item: 3)
        for row in finite.prefix(2) { _ = row.withUnsafeBufferPointer { two.next($0) } }
        let after: [[Float16]] = [[2, -.infinity, 2], Self.even, [-1, 3, 3]]
        for (row, top) in zip(Self.nonFiniteRows, [0, 0, 1] as [Int32]) {
            var chooser = ItemChooser(setting, item: 3)
            let rows = Array(finite.prefix(2)) + [row] + after
            let tokens = rows.map { row in row.withUnsafeBufferPointer { chooser.next($0) } }
            #expect(tokens == Array(expected.prefix(2)) + [top, 0, 0, 1])
            #expect(!chooser.finite && chooser.sampler.random.state == two.random.state)
        }
    }

    @Test(
        "The item samplers stop drawing at the first position where either row has a non-finite value, and that position and every later one are replay mismatches of an item that fails"
    )
    func samplersStopAtANonFinitePosition() {
        let setting = SamplingSetting(seed: 20_261_130)
        let before = [(Self.even, Self.even), (Self.nearTie.sequential, Self.nearTie.speculative)]
        let after = [(Self.even, Self.even), (Self.mismatch.sequential, Self.mismatch.speculative)]
        for row in Self.nonFiniteRows {
            for bad in [(row, Self.even), (Self.even, row)] {
                let rows = before + [bad] + after
                var chooser = ItemChooser(setting, item: 2)
                let tokens = rows.map { row in row.1.withUnsafeBufferPointer { chooser.next($0) } }
                var samplers = ItemSamplers(setting, item: 2)
                var comparison = ItemComparison()
                for (row, token) in zip(rows, tokens) {
                    let drawn = samplers.draw(sequential: row.0, speculative: row.1)
                    comparison.add(sequential: row.0, speculative: row.1, token: token, drawn: drawn)
                }
                var reference = ItemSamplers(setting, item: 2)
                var head = ItemComparison()
                for (row, token) in zip(before, tokens) {
                    let drawn = reference.draw(sequential: row.0, speculative: row.1)
                    head.add(sequential: row.0, speculative: row.1, token: token, drawn: drawn)
                }
                #expect(!samplers.finite && samplers.replay.random.state == reference.replay.random.state)
                #expect(samplers.sequentialChoice.random.state == reference.sequentialChoice.random.state)
                #expect(comparison.positions == 5 && comparison.nonFinite == row.count { !$0.isFinite })
                #expect(head.replayMismatches == 0 && comparison.replayMismatches == 3)
                #expect(comparison.firstReplayMismatch == 2)
                #expect(comparison.sequentialChoiceDiffers == head.sequentialChoiceDiffers)
                #expect(comparison.firstSequentialChoiceDiffers == head.firstSequentialChoiceDiffers)
                let outcome = ItemOutcome(band: "1-512", outputTokens: 5, error: nil, comparison: comparison)
                #expect(!outcome.passed && BandVerdict.judge([outcome])["1-512"]?.nonFinite == comparison.nonFinite)
            }
        }
    }
}
