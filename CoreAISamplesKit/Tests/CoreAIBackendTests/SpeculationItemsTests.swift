import Foundation
import Testing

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
}
