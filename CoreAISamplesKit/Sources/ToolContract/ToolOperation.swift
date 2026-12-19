package enum ToolOperation: String, Sendable {
    case rewrite, classify, embed

    package var modelID: String { model.rawValue }
    package var modelName: String { model.name }

    private var model: ToolModel {
        switch self {
        case .rewrite: .qwen
        case .classify: .jev
        case .embed: .embedding
        }
    }
}
