import Foundation
import Security

public enum ToolSignature {
    public static let service = "com.coreai-samples.DemoApp.LocalTools"

    package static func isValidIdentifier(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.utf8.count <= 255
            && identifier.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45
            })
    }

    package static func requirement(for identifier: String) -> String? {
        guard isValidIdentifier(identifier), let team = requirement() else { return nil }
        return team + " and identifier \"\(identifier)\""
    }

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
