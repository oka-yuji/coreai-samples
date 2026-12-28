import Foundation
import ToolContract

struct InferenceDelivery: Sendable {
    typealias Reply = @Sendable (Data) -> Void
    var id: UUID?
    var sequence = 0
    var lastSent = 0
    var pending: Reply?
    var latest: Data?
    var stopped: InferenceFailure?
    var finishing = false
    var complete = false
    var disconnected = false

    mutating func publish(_ result: InferenceResult) -> (Reply, Data)? {
        guard let id, !disconnected, !complete else { return nil }
        if stopped != nil && !result.isFinal { return nil }
        let response = stopped.map(InferenceResult.failure) ?? result
        sequence += 1
        complete = response.isFinal
        let value = InferenceEvent(id: id, sequence: sequence, result: response)
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        guard let reply = pending else {
            latest = data
            return nil
        }
        lastSent = sequence
        pending = nil
        return (reply, data)
    }

    mutating func read(_ id: UUID, after: Int, reply: @escaping Reply) -> Data? {
        guard self.id == id, !disconnected, pending == nil, after == lastSent, lastSent > 0 else { return Data() }
        if let data = latest {
            lastSent = sequence
            latest = nil
            return data
        }
        guard !complete else { return Data() }
        pending = reply
        return nil
    }
}
