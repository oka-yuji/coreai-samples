package enum ToolCategory: String, Sendable, CaseIterable {
    case question, research, implementation, review, other

    package var option: String {
        switch self {
        case .question: "Question or advice"
        case .research: "Research"
        case .implementation: "Implement or change"
        case .review: "Review"
        case .other: "Other or ambiguous"
        }
    }
}
