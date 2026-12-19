import ToolContract

public enum CATInput {
    public static let byteLimit = ToolText.byteLimit

    public static func isValid(_ text: String) -> Bool { ToolText.isValid(text) }

    public static func containsInvalidCharacters(_ text: String) -> Bool {
        ToolText.containsInvalidCharacters(text)
    }
}
