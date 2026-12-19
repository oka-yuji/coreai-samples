public enum ToolOperation: String, Sendable {
    case rewrite, classify, embed

    public var modelID: String { model.rawValue }
    public var modelName: String { model.name }

    private var model: ToolModel {
        switch self {
        case .rewrite: .qwen
        case .classify: .jev
        case .embed: .embedding
        }
    }
}
