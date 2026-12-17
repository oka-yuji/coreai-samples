public struct ToolSharingState: Sendable, Equatable {
    public internal(set) var status: ToolSharingStatus?
    public internal(set) var pending: ToolSharingEffect?
    public internal(set) var failed = false
    public init() {}
}
