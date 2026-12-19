import Foundation

public enum ToolText {
    public static let byteLimit = 8192

    public static func isValid(_ text: String) -> Bool {
        text.utf8.count <= byteLimit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !containsInvalidCharacters(text)
    }

    public static func containsInvalidCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            ($0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value))
                || $0.properties.isBidiControl
        }
    }
}
