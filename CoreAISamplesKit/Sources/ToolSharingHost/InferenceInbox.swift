import Foundation
import Synchronization
import ToolContract

final class InferenceInbox: Sendable {
    typealias Job = (request: InferenceRequest, peer: InferencePeer, deadline: ContinuousClock.Instant)
    private let queue = AsyncStream.makeStream(of: Job.self, bufferingPolicy: .bufferingOldest(1))
    private let current = Mutex<InferencePeer?>(nil)
    var jobs: AsyncStream<Job> { queue.stream }

    func submit(_ request: InferenceRequest, peer: InferencePeer) -> Bool {
        let deadline = ContinuousClock.now + .seconds(request.timeoutSeconds)
        return current.withLock { active in
            guard active == nil, case .enqueued = queue.continuation.yield((request, peer, deadline)) else {
                return false
            }
            active = peer
            return true
        }
    }

    func pressure() {
        let active = current.withLock { $0 }
        active?.interrupt(.memoryPressure)
    }

    func process(_ job: Job, perform: @escaping ToolServer.Reporting, release: @escaping @Sendable () async -> Void)
        async
    {
        let peer = job.peer
        let request = job.request
        let response = await withTaskGroup(of: InferenceResult.self) { group in
            group.addTask {
                guard !Task.isCancelled, ContinuousClock.now < job.deadline else { return .failure(.deadline) }
                guard peer.canStart else { return .failure(.cancelled) }
                let updates = InferenceUpdates { part in
                    if !part.isFinal && part.isValid(for: request.operation) { peer.publish(part) }
                }
                let value = await perform(request, updates)
                guard value.isFinal, value.isValid(for: request.operation) else { return .failure(.invalidOutput) }
                return value
            }
            group.addTask {
                var stops = peer.stops.makeAsyncIterator()
                return .failure(await stops.next() ?? .cancelled)
            }
            group.addTask {
                do { try await Task.sleep(until: job.deadline, clock: .continuous) } catch {
                    return .failure(.cancelled)
                }
                peer.interrupt(.deadline)
                return .failure(.deadline)
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? .failure(.failed)
        }
        let result = peer.finish(response, deadline: job.deadline)
        if case .failure = result { await release() }
        current.withLock { $0 = nil }
        peer.publish(result)
    }
}
