import Foundation
import Synchronization

final class ToolPeer: NSObject, LocalToolEndpoint, Sendable {
    private let inbox: ToolInbox
    private let phase = Mutex(ToolPeerPhase.new)
    private let disconnect = AsyncStream.makeStream(of: Void.self)

    private let endpoint: NSXPCListenerEndpoint?

    init(inbox: ToolInbox, endpoint: NSXPCListenerEndpoint? = nil) {
        self.inbox = inbox
        self.endpoint = endpoint
    }

    func inferenceEndpoint(withReply reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
        reply(endpoint)
    }

    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard
            phase.withLock({ current in
                guard current == .new else { return false }
                current = .running
                return true
            }), let input = ToolMessage.request(request)
        else {
            reply(ToolMessage.error("invalid"))
            return
        }
        let job = ToolJob(input: input, disconnect: disconnect.stream) { [weak self] data in
            guard self?.phase.withLock({ $0 == .running }) == true else { return }
            reply(data)
        }
        if !inbox.submit(job) { reply(ToolMessage.error("busy")) }
    }

    func end() {
        phase.withLock { $0 = .ended }
        disconnect.continuation.finish()
    }
}
