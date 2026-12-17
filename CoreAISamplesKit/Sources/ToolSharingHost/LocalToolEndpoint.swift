import Foundation

@objc(CoreAIToolsV1)
package protocol LocalToolEndpoint {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
