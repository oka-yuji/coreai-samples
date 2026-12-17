import Foundation
import Synchronization

final class ToolInbox: Sendable {
    private let channel = AsyncStream.makeStream(of: ToolJob.self, bufferingPolicy: .bufferingOldest(1))
    private let occupied = Mutex(false)
    var jobs: AsyncStream<ToolJob> { channel.stream }

    func submit(_ job: ToolJob) -> Bool {
        occupied.withLock { busy in
            guard !busy, case .enqueued = channel.continuation.yield(job) else { return false }
            busy = true
            return true
        }
    }

    func process(_ job: ToolJob, perform: @escaping ToolServer.Handler) async {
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
