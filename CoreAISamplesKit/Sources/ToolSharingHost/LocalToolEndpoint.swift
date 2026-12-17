import Foundation

@objc(CoreAIToolsV1)
protocol LocalToolEndpoint {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
