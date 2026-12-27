import Foundation

struct MuseProgress {
    private static let nextMessage = [Int32(200007)] + MuseFormat.reply + MuseFormat.recipient
    private var inAnswer = false
    private var bytes: [UInt8] = []
    private var previous = ""

    mutating func consume(_ tokens: [Int32], codec: any MuseCoding) throws -> String? {
        guard inAnswer else {
            inAnswer =
                tokens == MuseFormat.recipient || tokens.suffix(Self.nextMessage.count).elementsEqual(Self.nextMessage)
            return nil
        }
        guard let token = tokens.last, token < 200000 else { throw MuseInferenceError.invalidPrediction }
        try codec.append(token, to: &bytes)
        guard let current = String(bytes: bytes, encoding: .utf8) else { return nil }
        let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, previous != text else { return nil }
        guard !text.unicodeScalars.contains("\u{FFFD}"),
            !["<|", "<image>", "<video>"].contains(where: { text.contains($0) })
        else { throw MuseInferenceError.invalidPrediction }
        previous = text
        return text
    }
}
