package enum ToolOperation: String, Sendable {
    case rewrite, classify, embed, diagnoseDelivery

    package var modelID: String { model.rawValue }
    package var modelName: String { model.name }

    private var model: ToolModel {
        switch self {
        case .rewrite: .qwen
        case .classify, .diagnoseDelivery: .jev
        case .embed: .embedding
        }
    }
}
