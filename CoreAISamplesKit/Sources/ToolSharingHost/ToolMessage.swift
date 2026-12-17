import Foundation

public enum ToolMessage {
    static func request(_ data: Data) -> ToolInput? {
        guard data.count <= 65_536,
            let request = try? JSONDecoder().decode(ToolInput.self, from: data),
            request.version == 1, ["rewrite", "classify", "embed"].contains(request.operation),
            request.text.utf8.count <= 8192,
            !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
