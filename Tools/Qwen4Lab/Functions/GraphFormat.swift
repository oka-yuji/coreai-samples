import Foundation

struct GraphFormat: Decodable {
    let logits: String
    let layers: Int
    let kvPairs: Int

    static func validate(_ data: Data) throws {
        let root = try JSONSerialization.jsonObject(with: data)
        guard let dictionary = root as? [String: Any], let raw = dictionary["tr_format"] as? [String: Any] else {
            throw Problem.invalid("Missing tr_format")
        }
        let format = try Manifest.decoder.decode(GraphFormat.self, from: JSONSerialization.data(withJSONObject: raw))
        guard format.logits == "last", format.layers == 4, format.kvPairs == 1 else {
            throw Problem.invalid("Expected a last-position four-layer export")
        }
    }
}
