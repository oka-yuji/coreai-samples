import Foundation

enum CATWire {
    static func encode(_ operation: CATOperation, text: String) -> Data? {
        guard valid(text) else { return nil }
        return try? JSONEncoder().encode(CATRequest(operation: operation.rawValue, text: text))
    }

    static func decode(_ data: Data, for operation: CATOperation) -> CATResult {
        guard data.count <= 65_536, let reply = try? JSONDecoder().decode(CATReply.self, from: data),
            reply.version == 1
        else { return .failure(.failed) }
        guard reply.status == "ok" else { return .failure(CATFailure(rawValue: reply.status) ?? .failed) }
        switch operation {
        case .rewrite:
            guard let value = reply.value, valid(value), reply.vector == nil else { return .failure(.failed) }
            return .text(value)
        case .classify:
            guard let name = reply.value, let category = CATCategory(rawValue: name), reply.vector == nil else {
                return .failure(.failed)
            }
            return .category(category)
        case .embed:
            guard reply.value == nil, let vector = reply.vector, vector.count == 768, vector.allSatisfy(\.isFinite),
                abs(vector.reduce(0.0) { $0 + Double($1) * Double($1) } - 1) <= 0.0021
            else { return .failure(.failed) }
            return .vector(vector)
        }
    }

    static func valid(_ value: String) -> Bool {
        value.utf8.count <= 8192 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !value.unicodeScalars.contains {
                ($0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value))
                    || $0.properties.isBidiControl
            }
    }
}
