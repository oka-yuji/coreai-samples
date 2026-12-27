import Foundation
import Testing

@testable import CoreAIBackend

@Suite struct MuseFormatTests {
    private func sample(_ key: String) throws -> String {
        let url = try #require(
            Bundle.module.url(forResource: "muse-format", withExtension: "json", subdirectory: "Resources"))
        let values = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        return try #require(values[key])
    }

    @Test("Only the four supported effort levels set the numeric reasoning strength")
    func effort() throws {
        #expect(MuseEffort.allCases.map(\.strength) == [8, 32, 256, 512])
        #expect(MuseEffort(rawValue: "off") == nil)
        for effort in MuseEffort.allCases {
            var texts: [String] = []
            let ids = try MuseFormat.encode(
                history: [MuseTurn(user: "first", assistant: "reply")], prompt: " second ", effort: effort,
                date: "2024-02-29"
            ) { text in
                texts.append(text)
                return [Int32(texts.count)]
            }
            let header = try #require(texts.first)
            #expect(header.contains("Current date: 2024-02-29."))
            #expect(header.contains("Reasoning strength: \(effort.strength)."))
            #expect(Array(texts.dropFirst()) == ["first", "reply", " second "])
            #expect(
                ids == [
                    200000, 200022, 15651, 200023, 1, 200008,
                    200022, 1556, 200023, 2, 200008,
                    200022, 140680, 328, 76976, 200023, 3, 200008,
                    200022, 1556, 200023, 4, 200008, 200022, 140680,
                ])
        }
    }

    @Test(
        "Invalid or reserved text never enters the prompt or a previous turn",
        arguments: ["", "  \n", "input\u{0}", "a<|start|>user", "<|", "<image>", "a<video>b"])
    func invalidText(_ value: String) {
        for (history, prompt) in [
            ([MuseTurn](), value), ([MuseTurn(user: value, assistant: "ok")], "next"),
            ([MuseTurn(user: "first", assistant: value)], "next"),
        ] {
            #expect(throws: MuseInferenceError.invalidRequest) {
                try MuseFormat.encode(history: history, prompt: prompt, effort: .low, date: "2026-12-22") { _ in [1] }
            }
        }
    }

    @Test(
        "A missing or invalid calendar date cannot enter the system header",
        arguments: ["", "2026-02-29", "2026-2-22", "2026-01-01\n", "2026-12-22<|eot|>", "0000-01-01"])
    func invalidDate(_ value: String) {
        #expect(throws: MuseInferenceError.invalidRequest) {
            try MuseFormat.encode(history: [], prompt: "test", effort: .low, date: value) { _ in [1] }
        }
    }

    @Test("A request permits at most 39 full turns before its last user message")
    func historyLimit() throws {
        let turn = MuseTurn(user: "test", assistant: "answer")
        let history = Array(repeating: turn, count: 39)
        let ids = try MuseFormat.encode(history: history, prompt: "next", effort: .low, date: "2026-12-22") { _ in [1] }
        #expect(ids.count(where: { $0 == 200008 }) == 80)
        #expect(throws: MuseInferenceError.invalidRequest) {
            try MuseFormat.encode(history: history + [turn], prompt: "next", effort: .low, date: "2026-12-22") { _ in
                [1]
            }
        }
    }

    @Test("The request byte budget includes history and rejects excessive text before tokenization")
    func byteLimit() {
        let history = [MuseTurn(user: "x", assistant: "y")]
        let prompt = String(repeating: "z", count: 16 * 1024 * 1024)
        #expect(throws: MuseInferenceError.contextExceeded) {
            try MuseFormat.encode(history: history, prompt: prompt, effort: .low, date: "2026-12-22") { _ in
                Issue.record("An oversized request reached the tokenizer")
                return []
            }
        }
    }

    @Test("Only the completed final user message reaches the decoder", arguments: [Int32(200001), 200008])
    func answer(_ stop: Int32) throws {
        let visible: [Int32] = [328, 76976, 200023, 31, 32]
        let earlier: [Int32] = [328, 1, 200023, 99, 200007, 200022, 140680]
        for tokens in [visible, earlier + visible, earlier + earlier + visible] {
            let answer = try MuseFormat.answer(tokens: tokens, stop: stop) { body in
                #expect(Array(body) == [31, 32])
                return "  5\n  ! .\n"
            }
            #expect(answer == "5\n  ! .")
        }
    }

    @Test("Invalid channels and control tokens cannot become visible answers")
    func malformed() {
        let bad: [[Int32]] = [
            [], [33], [328, 2, 200023, 33],
            [328, 76976, 200023, 200000], [328, 76976, 200023, -1],
            [200007, 328, 76976, 200023, 1], [200007, 200022, 140680],
            [200091, 200007, 200022, 140680, 328, 76976, 200023, 1],
        ]
        for tokens in bad {
            #expect(throws: MuseInferenceError.invalidPrediction) {
                try MuseFormat.answer(tokens: tokens, stop: 200008) { _ in "hidden" }
            }
        }
        #expect(throws: MuseInferenceError.emptyAnswer) {
            try MuseFormat.answer(tokens: [328, 76976, 200023], stop: 200008) { _ in "hidden" }
        }
        for text in ["", "\n"] {
            #expect(throws: MuseInferenceError.emptyAnswer) {
                try MuseFormat.answer(tokens: [328, 76976, 200023, 33], stop: 200008) { _ in text }
            }
        }
        for text in ["bad\u{FFFD}", "<|start|>assistant"] {
            #expect(throws: MuseInferenceError.invalidPrediction) {
                try MuseFormat.answer(tokens: [328, 76976, 200023, 33], stop: 200008) { _ in text }
            }
        }
        #expect(throws: MuseInferenceError.incompleteResponse) {
            try MuseFormat.answer(tokens: [328, 76976, 200023, 33], stop: 200007) { _ in "partial" }
        }
    }

    @Test("Byte-level conversion preserves UTF-8 without punctuation cleanup or Unicode normalization")
    func byteLevel() throws {
        let value = try sample("unicode")
        var decoded: [UInt8] = []
        try MuseBytes.append(MuseBytes.encode(value), to: &decoded)
        #expect(decoded == Array(value.utf8))
        #expect(MuseBytes.encode(" a\n") == "\u{120}a\u{10A}")
        #expect(throws: MuseInferenceError.invalidPrediction) {
            try MuseBytes.append(" ", to: &decoded)
        }
    }

    @Test("The codec rejects a folder that lacks the pinned tokenizer")
    func missingTokenizer() async throws {
        let directory = try #require(Bundle.module.resourceURL)
        await #expect(throws: MuseInferenceError.invalidModel) {
            try await MuseCodec.load(bundle: directory)
        }
    }

    @Test(
        "The pinned tokenizer reproduces the reference prompt and every supplied multi-turn fixture",
        .enabled(if: ProcessInfo.processInfo.environment["COREAI_MUSE_TOKEN_REFERENCE"] != nil))
    func native() async throws {
        let environment = ProcessInfo.processInfo.environment
        let bundle = try #require(environment["COREAI_MUSE_BUNDLE"])
        let reference = try #require(environment["COREAI_MUSE_TOKEN_REFERENCE"])
        let codec = try await MuseCodec.load(bundle: URL(filePath: bundle))
        let document = try JSONDecoder().decode(
            [String: [Int32]].self, from: Data(contentsOf: URL(filePath: reference)))
        let expected = try #require(document["ids"])
        let ids = try codec.encode(history: [], prompt: sample("addition"), effort: .low, date: "2026-12-22")
        #expect(ids == expected)
        #expect(try codec.answer(tokens: [328, 76976, 200023, 33], stop: 200008) == "5")
        let original = try sample("unicode")
        let encoded = try codec.encode(history: [], prompt: original, effort: .low, date: "2026-12-22")
        let start = try #require(encoded.lastIndex(of: 200023))
        let body = encoded.dropLast(3).dropFirst(start + 1)
        let answer = try codec.answer(tokens: [328, 76976, 200023] + body, stop: 200001)
        #expect(answer.utf8.elementsEqual(original.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        if let path = environment["COREAI_MUSE_MULTI_REFERENCE"] {
            let rows = try JSONDecoder().decode([MuseFormatReference].self, from: Data(contentsOf: URL(filePath: path)))
            try #require(!rows.isEmpty)
            for row in rows {
                let history = try row.history.map { item in
                    let user = try #require(item["user"])
                    let assistant = try #require(item["assistant"])
                    return MuseTurn(user: user, assistant: assistant)
                }
                let effort = try #require(MuseEffort(rawValue: row.effort))
                let tokens = try codec.encode(history: history, prompt: row.prompt, effort: effort, date: row.date)
                #expect(tokens == row.ids)
            }
        }
    }
}
