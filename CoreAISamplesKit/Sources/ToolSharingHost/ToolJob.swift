import Foundation

struct ToolJob: Sendable {
    let input: ToolInput
    let disconnect: AsyncStream<Void>
    let reply: @Sendable (Data) -> Void
}
