import Foundation

public struct InferenceContinuation: Codable, Equatable, Sendable {
    public let retain: UUID
    public let previous: UUID?

    public init(retain: UUID, previous: UUID? = nil) {
        self.retain = retain
        self.previous = previous
    }
}
