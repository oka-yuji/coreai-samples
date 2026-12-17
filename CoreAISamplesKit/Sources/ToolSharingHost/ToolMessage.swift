import Foundation

public enum ToolMessage {
    struct Input: Decodable, Sendable {
        let version: Int
        let operation: String
        let text: String
    }

    private struct Reply: Encodable {
        let version = 1
        let status: String
        let value: String?
        let vector: [Float]?
    }

    static func request(_ data: Data) -> Input? {
        guard data.count <= 65_536,
            let request = try? JSONDecoder().decode(Input.self, from: data),
            request.version == 1, ["rewrite", "classify", "embed"].contains(request.operation),
            request.text.utf8.count <= 8192,
            !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return request
    }

    public static func success(_ text: String) -> Data {
        encode(Reply(status: "ok", value: text, vector: nil))
    }

    public static func embedding(_ vector: [Float]) -> Data {
        encode(Reply(status: "ok", value: nil, vector: vector))
    }

    public static func error(_ status: String) -> Data {
        encode(Reply(status: status, value: nil, vector: nil))
    }

    private static func encode(_ value: Reply) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)) ?? Data()
    }
}
