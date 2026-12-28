import Foundation

enum MuseFormat {
    static let recipient: [Int32] = [328, 76976, 200023]
    static let reply: [Int32] = [200022, 140680]
    private static let user: [Int32] = [200022, 1556, 200023]
    private static let start: [Int32] = [200000, 200022, 15651, 200023]
    private static let byteLimit = 16 * 1024 * 1024

    static func encode(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String,
        tokenize: (String) throws -> [Int32]
    ) throws -> [Int32] {
        guard history.count < 40, validDate(date) else { throw MuseInferenceError.invalidRequest }
        var remaining = byteLimit
        for text in history.flatMap({ [$0.user, $0.assistant] }) + [prompt] {
            guard text.utf8.count <= remaining else { throw MuseInferenceError.contextExceeded }
            remaining -= text.utf8.count
            guard validText(text) else { throw MuseInferenceError.invalidRequest }
        }
        var tokens = start
        tokens += try tokenize(instructions(date: date, effort: effort))
        tokens.append(200008)
        for turn in history {
            tokens += user
            tokens += try tokenize(turn.user)
            tokens.append(200008)
            tokens += reply
            tokens += recipient
            tokens += try tokenize(turn.assistant)
            tokens.append(200008)
        }
        tokens += user
        tokens += try tokenize(prompt)
        tokens.append(200008)
        tokens += reply
        return tokens
    }

    static func answer(
        tokens: [Int32], stop: Int32, decode: (ArraySlice<Int32>) throws -> String
    ) throws -> String {
        guard stop == 200001 || stop == 200008 else { throw MuseInferenceError.incompleteResponse }
        guard tokens.allSatisfy({ (0..<202048).contains($0) && $0 != 200091 && $0 != 200092 }) else {
            throw MuseInferenceError.invalidPrediction
        }
        var message = tokens[...]
        if let end = tokens.lastIndex(of: 200007) {
            message = tokens[(end + 1)...]
            guard message.starts(with: reply) else { throw MuseInferenceError.invalidPrediction }
            message = message.dropFirst(reply.count)
        }
        guard message.starts(with: recipient) else { throw MuseInferenceError.invalidPrediction }
        let body = message.dropFirst(recipient.count)
        guard !body.isEmpty else { throw MuseInferenceError.emptyAnswer }
        guard body.allSatisfy({ $0 < 200000 }) else { throw MuseInferenceError.invalidPrediction }
        let text = try decode(body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MuseInferenceError.emptyAnswer }
        guard validText(text), !text.unicodeScalars.contains("\u{FFFD}") else {
            throw MuseInferenceError.invalidPrediction
        }
        return text
    }

    private static func validText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.utf8.contains(0)
            && !["<|", "<image>", "<video>"].contains { text.range(of: $0, options: .literal) != nil }
    }

    private static func validDate(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.utf8.count) == [4, 2, 2],
            parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
            let year = Int(parts[0]), year > 0, let month = Int(parts[1]), let day = Int(parts[2])
        else { return false }
        return DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian))
    }

    private static func instructions(date: String, effort: MuseEffort) -> String {
        """
        You are an open source large language model trained by Meta Superintelligence Labs

        Knowledge cutoff: 2026-02-28.

        Current date: \(date).

        Reasoning strength: \(effort.strength).

        Use the appropriate recipient for each message:

        - "self": private reasoning and tool planning.
        - "commentary": user-visible intermediate updates while the assistant will continue working, \
        including messages sent to the user before or between tool calls.
        - "user": messages that end the assistant turn, such as a completed response or clarification question \
        that waits for the user's reply; do not use for pre-tool updates or partial responses.

        # Valid recipients: "self", "commentary", "user".
        """
    }
}
