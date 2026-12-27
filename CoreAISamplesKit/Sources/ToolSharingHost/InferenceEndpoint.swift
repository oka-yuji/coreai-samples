import Foundation

@objc(CoreAIInferenceV2)
package protocol InferenceEndpoint {
    func confirm(withReply reply: @escaping @Sendable (Int) -> Void)
    func begin(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    func next(_ id: UUID, after sequence: Int, withReply reply: @escaping @Sendable (Data) -> Void)
    func cancel(_ id: UUID, withReply reply: @escaping @Sendable (Bool) -> Void)
}
