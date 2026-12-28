import Foundation
import Testing
import ToolContract

@testable import CATKit

@MainActor
struct ExtendedDeadlineTests {
    @Test("Each inference watchdog preserves the teardown margin at its own limit")
    func duration() {
        let timer = CATDeadline()
        let long = InferenceOperation.extendedChat(model: "sample", prompt: "test")
        let normal = InferenceOperation.chat(model: "sample", prompt: "test")
        let cases = [(long, 10_800, 10_815), (long, 1801, 1816), (normal, 1800, 1815), (normal, 120, 135)]
        for (operation, timeout, expected) in cases {
            let request = InferenceRequest(id: UUID(), operation: operation, timeoutSeconds: timeout)
            timer.schedule(inference: request) {}
            #expect(timer.seconds == expected)
            timer.disable()
        }
        timer.schedule(timeout: Int.max) {}
        #expect(timer.seconds == 1800)
        timer.disable()
    }

    @Test("Escaping can exhaust the wire limit before the text limit")
    func envelope() throws {
        let operation = InferenceOperation.extendedChat(
            model: "sample", prompt: String(repeating: "\n", count: 8 * 1024 * 1024 - 1) + "x")
        let request = InferenceRequest(id: UUID(), operation: operation)
        try request.validate()
        let data = try JSONEncoder().encode(request)
        #expect(data.count > operation.requestBytes)
        #expect(throws: InferenceFailure.invalid) { try InferenceJSON.decode(InferenceRequest.self, from: data) }
    }
}
