import ToolContract

public enum LocalTool: String, Sendable {
    case rewrite, classify, embed, diagnoseDelivery

    var modelID: String {
        switch self {
        case .rewrite: ToolOperation.rewrite.modelID
        case .classify: ToolOperation.classify.modelID
        case .diagnoseDelivery: ToolOperation.diagnoseDelivery.modelID
        case .embed: ToolOperation.embed.modelID
        }
    }
}
