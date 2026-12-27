import Foundation
import ToolContract

public struct InferenceIntegration: Sendable {
    let client: String
    let perform: ToolServer.Reporting
    let release: @Sendable () async -> Void

    public init?(library: URL, perform: @escaping ToolServer.Infer, release: @escaping @Sendable () async -> Void) {
        self.init(
            library: library,
            reporting: { request, updates in await perform(request) { updates($0) } },
            release: release)
    }

    public init?(library: URL, reporting: @escaping ToolServer.Reporting, release: @escaping @Sendable () async -> Void)
    {
        let url = library.appending(path: "InferenceClient.txt")
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == geteuid(), info.st_mode & 0o022 == 0, info.st_size <= 256,
            let content = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        let id = content.hasSuffix("\n") ? String(content.dropLast()) : content
        guard ToolSignature.isValidIdentifier(id) else { return nil }
        self.client = id
        self.perform = reporting
        self.release = release
    }
}
