import CATKit
import Testing
import ToolContract

@Suite(.timeLimit(.minutes(1)))
struct ToolContractTests {
    @Test("SDK-2 The model options map to the same categories the client decodes")
    func categories() {
        #expect(ToolCategory.allCases.map(\.rawValue) == CATCategory.allCases.map(\.rawValue))
        #expect(
            ToolCategory.allCases.map(\.option)
                == ["Question or advice", "Research", "Implement or change", "Review", "Other or ambiguous"])
    }
}
