import Foundation
import Security

@objc(CoreAIToolsV1)
protocol LocalToolEndpoint {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}

public enum ToolSignature {
    public static let service = "com.coreai-samples.DemoApp.LocalTools"

    public static func requirement() -> String? {
        var code: SecCode?
        var signature: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &signature) == errSecSuccess, let signature,
            SecCodeCopySigningInformation(signature, flags, &info) == errSecSuccess,
            let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
            team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
        else { return nil }
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
}
