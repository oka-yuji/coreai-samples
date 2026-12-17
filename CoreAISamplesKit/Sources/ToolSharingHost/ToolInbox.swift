import Foundation
import Synchronization

final class ToolPeer: NSObject, LocalToolEndpoint, Sendable {
    private enum Phase { case new, running, ended }

    private let inbox: ToolInbox
    private let phase = Mutex(Phase.new)
    private let disconnect = AsyncStream.makeStream(of: Void.self)

    init(inbox: ToolInbox) { self.inbox = inbox }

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
        let job = ToolInbox.Job(input: input, disconnect: disconnect.stream) { [weak self] data in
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

final class ToolInbox: Sendable {
    struct Job: Sendable {
        let input: ToolMessage.Input
        let disconnect: AsyncStream<Void>
        let reply: @Sendable (Data) -> Void
    }

    private let channel = AsyncStream.makeStream(of: Job.self, bufferingPolicy: .bufferingOldest(1))
    private let occupied = Mutex(false)
    var jobs: AsyncStream<Job> { channel.stream }

    func submit(_ job: Job) -> Bool {
        occupied.withLock { busy in
            guard !busy, case .enqueued = channel.continuation.yield(job) else { return false }
            busy = true
            return true
        }
    }

    func process(_ job: Job, perform: @escaping ToolServer.Handler) async {
        let data = await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                guard !Task.isCancelled else { return nil }
                return await perform(job.input.operation, job.input.text)
            }
            group.addTask {
                var iterator = job.disconnect.makeAsyncIterator()
                _ = await iterator.next()
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
        occupied.withLock { $0 = false }
        if let data { job.reply(data) }
    }
}
