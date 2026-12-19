import CATKit
import CATKitModels
import Testing

@Suite(.timeLimit(.minutes(1)))
struct CATContractTests {
    @Test(
        "SDK-1 A client can check the UTF-8 boundary and the permitted characters before a request",
        arguments: [
            (2048, "", true), (2048, "a", false), (0, "a\t\r\nb", true), (0, "a\u{200D}b", true),
            (0, "", false), (0, " \t\r\n", false), (0, "a\0b", false), (0, "a\u{0085}b", false),
            (0, "a\u{202E}b", false), (0, "a\u{2066}b", false),
        ])
    func input(symbols: Int, suffix: String, accepted: Bool) {
        #expect(CATInput.byteLimit == 8192)
        let text = String(repeating: "\u{1F34E}", count: symbols) + suffix
        #expect(CATInput.isValid(text) == accepted)
    }

    @Test(
        "SDK-1 Character diagnostics are independent of length and whitespace checks",
        arguments: [
            ("", false), (" \t\r\n", false), ("a\u{200D}b", false), ("\0", true), ("\u{0085}", true),
            ("\u{202E}", true), ("\u{2066}", true),
        ])
    func illegalCharacters(suffix: String, rejected: Bool) {
        #expect(CATInput.containsInvalidCharacters(suffix) == rejected)
        let overlong = String(repeating: "x", count: CATInput.byteLimit + 1) + suffix
        #expect(CATInput.containsInvalidCharacters(overlong) == rejected)
    }

    @Test(
        "SDK-2 Each v1 operation identifies the registered model an app should show",
        arguments: [
            (CATOperation.rewrite, CATModel.qwen, "qwen3.8-27b", "Qwen3.8 27B"),
            (.classify, .jev, "jev-27b", "JEV-27B"),
            (.embed, .embedding, "embeddinggemma2", "EmbeddingGemma 2"),
        ])
    func models(operation: CATOperation, model: CATModel, id: String, name: String) {
        #expect(operation.modelID == id)
        #expect(operation.modelID == model.rawValue)
        #expect(operation.modelName == name)
    }

    @Test("SDK-2 Each model option returns its original category at the same index")
    func categories() {
        #expect(CATCategory.allCases.map(\.rawValue) == ["question", "research", "implementation", "review", "other"])
        #expect(
            CATCategory.allCases.map(\.option)
                == ["Question or advice", "Research", "Implement or change", "Review", "Other or ambiguous"])
    }
}
