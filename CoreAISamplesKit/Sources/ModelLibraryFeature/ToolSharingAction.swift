public enum ToolSharingAction: Sendable {
    case request(ToolSharingEffect)
    case finished(ToolSharingEffect, ToolSharingStatus, Bool)
}
