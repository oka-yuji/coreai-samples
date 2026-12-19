import CATKit
import CATKitModels
import Testing

@Suite(.timeLimit(.minutes(1)))
struct CATContractTests {
    @Test("SDK-1 A client can check the UTF-8 boundary and the permitted characters before a request")
    func input() {
        #expect(CATInput.byteLimit == 8192)
        let full = String(repeating: "\u{1F34E}", count: 2048)
        for valid in [full, "a\t\r\nb", "a\u{200D}b"] {
            #expect(CATInput.isValid(valid))
        }
        for invalid in ["", " \t\r\n", full + "a", "a\0b", "a\u{0085}b", "a\u{202E}b", "a\u{2066}b"] {
            #expect(!CATInput.isValid(invalid))
        }
    }

    @Test("SDK-2 Each v1 operation identifies the registered model an app should show")
    func models() {
        for (operation, model, name) in [
            (CATOperation.rewrite, CATModel.qwen, "Qwen3.8 27B"),
            (.classify, .jev, "JEV-27B"),
            (.embed, .embedding, "EmbeddingGemma 2"),
        ] {
            #expect(operation.modelID == model.rawValue)
            #expect(operation.modelName == name)
        }
        #expect(CATCategory.allCases.map(\.rawValue) == ["question", "research", "implementation", "review", "other"])
    }
}
