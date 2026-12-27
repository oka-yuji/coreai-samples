import Foundation
import LocalToolsRuntime
import ModelLibraryFeature
import ModelLibraryRuntime
import ModelLibraryStorage
import SwiftUI
import ToolSharingHost

struct DemoApp: App {
    static let defaultSize = CGSize(width: 1040, height: 720)
    @NSApplicationDelegateAdaptor(ConversationLifetime.self) private var lifetime
    var body: some Scene {
        WindowGroup("Core AI Tools") {
            if LaunchArguments.flag("--product-preview") {
                ProductPreviewRoot()
            } else {
                DemoRootView(lifetime: lifetime)
            }
        }
        .defaultSize(Self.defaultSize)
        Settings { ToolSharingSettings() }
    }
}

@main
enum DemoAppMain {
    static func main() async {
        if LaunchArguments.flag("--local-tools-service") {
            let service = LocalToolService(library: MacModelLibraryServices.root)
            let handle: ToolServer.Handler = { operation, text in
                guard let tool = LocalTool(rawValue: operation) else { return ToolMessage.error("invalid") }
                switch await service.handle(tool, text: text) {
                case .text(let draft), .category(let draft): return ToolMessage.success(draft)
                case .vector(let values): return ToolMessage.embedding(values)
                case .failure(let error): return ToolMessage.error(error.rawValue)
                }
            }
            let integration = InferenceIntegration(
                library: MacModelLibraryServices.root,
                reporting: { request, emit in
                    await service.infer(request, updates: emit)
                }, release: { await service.unload() })
            exit(await ToolServer.run(inference: integration, expire: { await service.expireIdle() }, perform: handle))
        }
        if let strategy = LaunchArguments.value("--rag-strategy"),
            !["flat", "structure-bm25", "structure-llm"].contains(strategy)
        {
            FileHandle.standardError.write(Data("Unsupported RAG strategy.\n".utf8))
            exit(1)
        }
        if let manifest = LaunchArguments.value("--rag-eval") {
            exit(await RAGEvaluationCommand.run(manifestURL: URL(filePath: manifest)))
        }
        if let configuration = LaunchArguments.value("--image-generation-check") {
            exit(await ImageDiagnosticCommand.run(configuration: URL(filePath: configuration)))
        }
        if let directory = LaunchArguments.value("--image-search-eval"),
            let folder = LaunchArguments.value("--embedding-bundle")
        {
            exit(await ImageSearchSelfTest.run(directory: URL(filePath: directory), folder: URL(filePath: folder)))
        }
        if let input = LaunchArguments.value("--muse-chat-check") {
            exit(await MuseChatCheck.run(file: URL(filePath: input)))
        }
        if let output = LaunchArguments.value("--model-library-selftest") {
            exit(
                await ModelLibrarySelfTest.run(
                    output: URL(filePath: output), root: MacModelLibraryServices.root,
                    registry: MacModelLibraryServices.assembly.registry, acquire: LaunchArguments.value("--acquire"),
                    importBundle: LaunchArguments.value("--import-bundle").map { URL(filePath: $0) },
                    unconnectedDemoIDs: MacModelLibraryServices.unconnectedDemoIDs, platform: .macOS,
                    catalog: { try MacDemoCatalog.make(library: MacModelLibraryServices.root) }))
        }
        if LaunchArguments.flag("--check-localization") {
            var failures = 0
            let check = { (name: String, passed: Bool, detail: String) in
                print("\(passed ? "PASS" : "FAIL") \(name): \(detail)")
                if !passed { failures += 1 }
            }
            LibrarySelectionSelfTest.checkPresentation(check)
            SpeechAssembly.checkMinimumHeight(check)
            SpeechAssembly.checkPhaseText(check)
            if failures > 0 { exit(1) }
            DemoLocalizationCheck.run()
            return
        }
        if let directory = LaunchArguments.value("--product-source-check") {
            await ProductSelfTest.run(directory: directory, modelFolder: nil)
            return
        }
        if let directory = LaunchArguments.value("--product-e2e") {
            guard let folder = LaunchArguments.value("--extract") else {
                FileHandle.standardError.write(Data("Set --extract to a GLiNER bundle folder.\n".utf8))
                exit(1)
            }
            await ProductSelfTest.run(directory: directory, modelFolder: folder)
            return
        }
        if let directory = LaunchArguments.value("--recipe-e2e") {
            await RecipeSelfTest.run(directory: directory)
            return
        }
        if let directory = LaunchArguments.value("--decide-e2e") {
            await DecideSelfTest.run(directory: directory)
            return
        }
        if LaunchArguments.flag("--decide-json") {
            await DecideCommand.run()
            return
        }
        if LaunchArguments.flag("--selftest") {
            SelfTest.run()
        }
        if LaunchArguments.flag("--agent-selftest") {
            AgentSelfTest.run()
        }
        if LaunchArguments.flag("--agent-e2e") {
            AgentSelfTest.runEndToEnd()
        }
        if LaunchArguments.value("--extract-eval") != nil {
            ExtractEval.run()
        }
        DemoApp.main()
    }
}
