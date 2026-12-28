import Foundation

package enum InferenceJSON {
    package static let maximumBytes = 524_288
    package static let extendedBytes = 16 * 1024 * 1024

    package static func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
        let byteLimit = type == InferenceRequest.self ? extendedBytes : maximumBytes
        guard data.count <= byteLimit, String(data: data, encoding: .utf8) != nil else {
            throw InferenceFailure.invalid
        }
        let value = try JSONDecoder().decode(type, from: data)
        if let request = value as? InferenceRequest, data.count > request.operation.requestBytes {
            throw InferenceFailure.invalid
        }
        let normalized = try JSONEncoder().encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
            object.isEqual(try JSONSerialization.jsonObject(with: normalized)),
            try fieldCount(data) == fieldCount(normalized)
        else { throw InferenceFailure.invalid }
        return value
    }

    private static func fieldCount(_ data: Data) throws -> Int {
        var quoted = false
        var escaped = false
        var comma = false
        var count = 0
        for byte in data {
            if quoted {
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                } else if byte == 34 {
                    quoted = false
                }
            } else if ![9, 10, 13, 32].contains(byte) {
                if comma && (byte == 93 || byte == 125) { throw InferenceFailure.invalid }
                quoted = byte == 34
                comma = byte == 44
                if byte == 58 { count += 1 }
            }
        }
        return count
    }
}
