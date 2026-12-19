import ToolContract

public enum CATOperation: String, Sendable {
    case rewrite, classify, embed

    public var modelID: String { operation.modelID }
    public var modelName: String { operation.modelName }

    private var operation: ToolOperation {
        switch self {
        case .rewrite: .rewrite
        case .classify: .classify
        case .embed: .embed
        }
    }
}
