import Foundation

package struct MuseContinuation: Sendable {
    let retain: UUID
    let previous: UUID?

    package init(retain: UUID, previous: UUID? = nil) {
        self.retain = retain
        self.previous = previous
    }
}
