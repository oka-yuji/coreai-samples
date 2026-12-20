import CoreAIBackend

enum DeliveryDiagnosis: String, CaseIterable {
    case signing, build, apple, network, implementation, unknown

    private var option: String {
        switch self {
        case .signing: "Code signing, certificates or provisioning"
        case .build: "Build settings, dependencies or toolchain"
        case .apple: "Apple services, processing or distribution"
        case .network: "Network connectivity or DNS"
        case .implementation: "Source code or application logic"
        case .unknown: "Insufficient evidence or another cause"
        }
    }

    static func classify(
        _ text: String, select: (TypedDecisionRequest) async throws -> Int
    ) async throws -> LocalToolResult {
        let choices = allCases
        let request = TypedDecisionRequest(
            state: text,
            question:
                "Where should we investigate this delivery failure first? If unclear, choose insufficient evidence.",
            kind: .choice, options: choices.map(\.option))
        let index = try await select(request)
        guard choices.indices.contains(index) else { throw LocalToolFailure.failed }
        return .category(choices[index].rawValue)
    }
}
