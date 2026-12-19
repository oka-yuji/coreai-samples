import ToolContract

public enum CATModel: Sendable, CaseIterable, RawRepresentable {
    case qwen, jev, embedding

    public init?(rawValue: String) {
        guard let model = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = model
    }

    public var rawValue: String {
        switch self {
        case .qwen: ToolModel.qwen.rawValue
        case .jev: ToolModel.jev.rawValue
        case .embedding: ToolModel.embedding.rawValue
        }
    }
}
