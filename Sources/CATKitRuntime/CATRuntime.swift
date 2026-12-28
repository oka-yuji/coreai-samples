import Foundation
import LocalToolsRuntime
import ToolSharingHost

@MainActor
public enum CATRuntime {
    public static func serve(hostID: String, library: URL) async -> Int32 {
        let service = LocalToolService(library: library)
        let handle: ToolServer.Handler = { operation, text in
            guard let tool = LocalTool(rawValue: operation) else { return ToolMessage.error("invalid") }
            switch await service.handle(tool, text: text) {
            case .text(let value), .category(let value): return ToolMessage.success(value)
            case .vector(let vector): return ToolMessage.embedding(vector)
            case .failure(let failure): return ToolMessage.error(failure.rawValue)
            }
        }
        let integration = InferenceIntegration(
            library: library,
            reporting: { request, emit in
                await service.infer(request, updates: emit)
            }, release: { await service.unload() })
        return await ToolServer.runEmbedded(
            hostID: hostID, inference: integration, expire: { await service.expireIdle() }, perform: handle)
    }
}
