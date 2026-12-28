import Foundation

public struct InferenceRequest: Codable, Equatable, Sendable {
    public let version: Int
    public let id: UUID
    public let timeoutSeconds: Int
    public let operation: InferenceOperation

    public let continuation: InferenceContinuation?

    public init(id: UUID, operation: InferenceOperation, timeoutSeconds: Int = 600) {
        self.init(id: id, operation: operation, timeoutSeconds: timeoutSeconds, continuation: nil)
    }

    public init(
        id: UUID, operation: InferenceOperation, timeoutSeconds: Int = 600,
        continuation: InferenceContinuation?
    ) {
        self.continuation = continuation
        version = 2
        self.id = id
        self.timeoutSeconds = timeoutSeconds
        self.operation = operation
    }

    public func validate() throws {
        guard version == 2 else { throw InferenceFailure.unsupported }
        if let continuation {
            guard case .extendedChat(_, _, let history, _, _) = operation,
                continuation.retain != id, continuation.previous != id,
                continuation.previous != continuation.retain,
                continuation.previous == nil || !history.isEmpty
            else { throw InferenceFailure.invalid }
        }
        let seconds = operation.isExtendedChat ? InferenceCapabilities.extendedSeconds : 1800
        guard (1...seconds).contains(timeoutSeconds) else { throw InferenceFailure.limitExceeded }
        let text: [String]
        let model: String
        let limit: Int
        switch operation {
        case .capabilities: return
        case .extendedCapabilities(let key), .prefixCapabilities(let key):
            guard Self.validID(key) else { throw InferenceFailure.invalid }
            return
        case .embed(let key, _, let input):
            guard input.utf8.count <= ToolText.byteLimit else { throw InferenceFailure.limitExceeded }
            text = [input]
            model = key
            limit = 1
        case .chat(let key, let prompt, let history, _, let count),
            .extendedChat(let key, let prompt, let history, _, let count):
            guard history.count < 40 else { throw InferenceFailure.limitExceeded }
            text = [prompt] + history.flatMap { [$0.user, $0.assistant] }
            model = key
            limit = count
        case .propose(let key, let goal, let sources, _, let count):
            guard !sources.isEmpty, sources.keys.allSatisfy(Self.validID) else { throw InferenceFailure.invalid }
            guard sources.count <= 64 else { throw InferenceFailure.limitExceeded }
            text = [goal] + sources.values
            model = key
            limit = count
        }
        let maxText = operation.isExtendedChat ? InferenceCapabilities.extendedTextBytes : 65_536
        guard (1...4096).contains(limit), text.reduce(0, { $0 + $1.utf8.count }) <= maxText else {
            throw InferenceFailure.limitExceeded
        }
        guard Self.validID(model), text.allSatisfy(Self.validText) else { throw InferenceFailure.invalid }
    }

    package static func validText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ToolText.containsInvalidCharacters(text)
            && !["<|", "<image>", "<video>", "\u{FFFD}"].contains { text.contains($0) }
    }

    static func validID(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count)
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || [45, 46, 58, 64, 95].contains($0)
            }
    }
}
