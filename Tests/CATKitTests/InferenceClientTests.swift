import Foundation
import Testing
import ToolContract

@testable import CATKit

@MainActor
struct InferenceClientTests {
    @Test("Late and mismatched responses cannot complete a request twice")
    func correlation() {
        let id = UUID()
        let request = InferenceRequest(id: id, operation: .chat(model: "sample", prompt: "X"))
        let listener = NSXPCListener.anonymous()
        defer { listener.invalidate() }
        for otherID in [id, UUID()] {
            let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
            var seen: [InferenceResult] = []
            let client = CATInferenceClient(request: request, connection: connection) { seen.append($0.result) }
            client.accept(InferenceEvent(id: id, sequence: 1, result: .partial(text: "A")))
            client.accept(InferenceEvent(id: otherID, sequence: otherID == id ? 1 : 2, result: .partial(text: "Stale")))
            client.accept(
                InferenceEvent(id: id, sequence: 3, result: .answer(text: "Late", inputTokens: 1, generatedTokens: 2)))
            client.cancel()
            #expect(seen == [.partial(text: "A"), .failure(.invalidOutput)])
        }
    }

    @Test("Inference keeps its cleanup allowance at the server limit without extending legacy requests")
    func deadlineAllowance() throws {
        let timer = CATDeadline()
        defer { timer.disable() }
        timer.schedule(timeout: 1815) {}
        #expect(timer.seconds == 1800)
        let request = InferenceRequest(id: UUID(), operation: .capabilities, timeoutSeconds: 1800)
        try request.validate()
        timer.schedule(inference: request) {}
        #expect(timer.seconds == 1815)
        timer.schedule(inference: InferenceRequest(id: UUID(), operation: .capabilities)) {}
        #expect(timer.seconds == 615)
    }
}
