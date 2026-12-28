import Foundation

@objc(CoreAIToolsV1)
package protocol LocalToolEndpoint {
    func inferenceEndpoint(withReply reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void)
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
