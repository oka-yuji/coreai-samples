import Foundation
import Testing

@testable import ToolSharingHost

struct InferenceAccessTests {
    @Test("Inference is opt-in and a single local signing identifier must be configured")
    func grant() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let file = root.appending(path: "InferenceClient.txt")
        func integration() -> InferenceIntegration? {
            InferenceIntegration(library: root, perform: { _, _ in .failure(.failed) }, release: {})
        }
        #expect(integration() == nil)
        for invalid in ["", "two\nnames", "a\" or true", "*", String(repeating: "x", count: 256)] {
            try Data(invalid.utf8).write(to: file)
            #expect(integration() == nil)
        }
        try Data("org.example.client\n".utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(integration()?.client == "org.example.client")
        try manager.setAttributes([.posixPermissions: 0o666], ofItemAtPath: file.path)
        #expect(integration() == nil)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let target = root.appending(path: "target")
        try manager.moveItem(at: file, to: target)
        try manager.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(integration() == nil)
    }
}
