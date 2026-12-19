import Foundation
import ToolContract

public enum ToolMessage {
    static func request(_ data: Data) -> ToolInput? {
        guard data.count <= 65_536,
            let request = try? JSONDecoder().decode(ToolInput.self, from: data),
            request.version == 1, ToolOperation(rawValue: request.operation) != nil, ToolText.isValid(request.text)
        else { return nil }
        return request
    }

    public static func success(_ text: String) -> Data {
        encode(ToolReply(status: "ok", value: text, vector: nil))
    }

    public static func embedding(_ vector: [Float]) -> Data {
        encode(ToolReply(status: "ok", value: nil, vector: vector))
    }

    public static func error(_ status: String) -> Data {
        encode(ToolReply(status: status, value: nil, vector: nil))
    }

    private static func encode(_ value: ToolReply) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)) ?? Data()
    }
}
