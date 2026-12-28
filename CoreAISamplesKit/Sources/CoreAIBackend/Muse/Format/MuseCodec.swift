import CryptoKit
import Foundation
import Hub
import Tokenizers

struct MuseCodec: Sendable {
    private let split: NSRegularExpression
    private let bpe: PreTrainedTokenizer
    private static let digest = "c9dbee66967b58f31a7c27f723c3760da3526ccd0427578e8905b0abb0031c4d"

    static func load(bundle: URL) async throws -> MuseCodec {
        try Task.checkCancellation()
        let url = bundle.appending(path: "tokenizer/tokenizer.json")
        guard let data = try? Data(contentsOf: url), data.count == 28_129_897,
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest,
            let raw = try JSONSerialization.jsonObject(with: data) as? [NSString: Any]
        else { throw MuseInferenceError.invalidModel }
        let config = Config(raw)
        let model = config["model"]
        guard let pattern = config["pre_tokenizer"]["pretokenizers"][0]["pattern"]["Regex"].string(),
            model["ignore_merges"].boolean() == true, model["merges"].array() != nil,
            model["vocab"].dictionary()?.count == 200_000
        else { throw MuseInferenceError.invalidModel }
        try Task.checkCancellation()
        let bpe = try PreTrainedTokenizer(
            tokenizerConfig: ["tokenizer_class": "TokenizersBackend"],
            tokenizerData: ["model": model])
        let codec = MuseCodec(split: try NSRegularExpression(pattern: pattern), bpe: bpe)
        guard try codec.tokenize(" to=user") == Array(MuseFormat.recipient.dropLast()) else {
            throw MuseInferenceError.invalidModel
        }
        return codec
    }

    func encode(history: [MuseTurn], prompt: String, effort: MuseEffort, date: String) throws -> [Int32] {
        try MuseFormat.encode(history: history, prompt: prompt, effort: effort, date: date, tokenize: tokenize)
    }

    func append(_ token: Int32, to bytes: inout [UInt8]) throws {
        guard let piece = bpe.convertIdToToken(Int(token)) else { throw MuseInferenceError.invalidPrediction }
        try MuseBytes.append(piece, to: &bytes)
    }

    func answer(tokens: [Int32], stop: Int32) throws -> String {
        try MuseFormat.answer(tokens: tokens, stop: stop) { ids in
            var bytes: [UInt8] = []
            for token in ids {
                try append(token, to: &bytes)
            }
            guard let text = String(bytes: bytes, encoding: .utf8) else { throw MuseInferenceError.invalidPrediction }
            return text
        }
    }

    private func tokenize(_ text: String) throws -> [Int32] {
        try Task.checkCancellation()
        let source = text as NSString
        var offset = 0
        var ids: [Int32] = []
        let range = NSRange(location: 0, length: source.length)
        for match in split.matches(in: text, range: range) {
            try Task.checkCancellation()
            guard match.range.location == offset, match.range.length > 0 else {
                throw MuseInferenceError.invalidRequest
            }
            offset = NSMaxRange(match.range)
            let word = MuseBytes.encode(source.substring(with: match.range))
            if let token = bpe.convertTokenToId(word) {
                ids.append(Int32(token))
            } else {
                let pieces = bpe.tokenize(text: word)
                guard !pieces.isEmpty else { throw MuseInferenceError.invalidModel }
                for piece in pieces {
                    guard let token = bpe.convertTokenToId(piece) else { throw MuseInferenceError.invalidModel }
                    ids.append(Int32(token))
                }
            }
        }
        guard offset == source.length else { throw MuseInferenceError.invalidRequest }
        return ids
    }
}
