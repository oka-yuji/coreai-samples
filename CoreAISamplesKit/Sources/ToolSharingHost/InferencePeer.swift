import Foundation
import Synchronization
import ToolContract

final class InferencePeer: NSObject, InferenceEndpoint, Sendable {
    private let delivery = Mutex(InferenceDelivery())
    private let stop = AsyncStream.makeStream(of: InferenceFailure.self, bufferingPolicy: .bufferingOldest(1))
    private let inbox: InferenceInbox
    var stops: AsyncStream<InferenceFailure> { stop.stream }

    init(inbox: InferenceInbox) { self.inbox = inbox }

    func confirm(withReply reply: @escaping @Sendable (Int) -> Void) { reply(2) }

    func begin(_ data: Data, withReply reply: @escaping InferenceDelivery.Reply) {
        guard let request = try? InferenceJSON.decode(InferenceRequest.self, from: data),
            delivery.withLock({ state in
                guard state.id == nil, !state.disconnected else { return false }
                state.id = request.id
                state.pending = reply
                return true
            })
        else {
            reply(Data())
            return
        }
        do {
            try request.validate()
            if !inbox.submit(request, peer: self) { publish(.failure(.busy)) }
        } catch {
            publish(.failure(error as? InferenceFailure ?? .invalid))
        }
    }

    func next(_ id: UUID, after sequence: Int, withReply reply: @escaping InferenceDelivery.Reply) {
        if let value = delivery.withLock({ $0.read(id, after: sequence, reply: reply) }) { reply(value) }
    }

    func cancel(_ id: UUID, withReply reply: @escaping @Sendable (Bool) -> Void) {
        reply(interrupt(.cancelled, id: id))
    }

    @discardableResult
    func interrupt(_ failure: InferenceFailure, id: UUID? = nil) -> Bool {
        let accepted = delivery.withLock { state in
            guard !state.complete, !state.finishing, state.stopped == nil, id == nil || state.id == id else {
                return false
            }
            state.stopped = failure
            return true
        }
        if accepted { stop.continuation.yield(failure) }
        return accepted
    }

    var canStart: Bool {
        delivery.withLock { !$0.disconnected && $0.stopped == nil }
    }

    func finish(_ result: InferenceResult, deadline: ContinuousClock.Instant) -> InferenceResult {
        delivery.withLock { state in
            state.finishing = true
            if state.stopped == nil && .now >= deadline { state.stopped = .deadline }
            return state.stopped.map(InferenceResult.failure) ?? result
        }
    }

    func end() {
        delivery.withLock { state in
            state.disconnected = true
            state.pending = nil
            state.latest = nil
        }
        interrupt(.cancelled)
        stop.continuation.finish()
    }

    func publish(_ result: InferenceResult) {
        if let (reply, data) = delivery.withLock({ $0.publish(result) }) { reply(data) }
    }
}
