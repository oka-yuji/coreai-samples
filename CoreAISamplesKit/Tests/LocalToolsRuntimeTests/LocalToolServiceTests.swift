import Foundation
import Testing

@testable import LocalToolsRuntime

@Suite(.timeLimit(.minutes(1)))
struct LocalToolServiceTests {
    @Test("RT1 Only complete responses with valid user text can become a draft")
    func truncation() throws {
        #expect(try LiveTools.completedDraft("partial", reason: "maxTokens") == .failure(.invalid))
        for reason in ["other", nil] {
            #expect(throws: LocalToolFailure.failed) { try LiveTools.completedDraft("partial", reason: reason) }
        }
        let draft = "a\u{200D}b"
        #expect(try LiveTools.completedDraft(draft, reason: "stopToken") == .text(draft))
        #expect(!LocalToolService.valid("a\u{202E}b"))
    }

    @Test("RT3 A failed generation releases the model before the next request")
    func retry() async {
        let service = LocalToolService { _ in
            { _, text in
                if text == "fail" { throw LocalToolFailure.failed }
                return .text(text)
            }
        }
        #expect(await service.handle(.rewrite, text: "fail") == .failure(.failed))
        #expect(await service.resident == nil)
        #expect(await service.handle(.rewrite, text: "retry") == .text("retry"))
    }

    @Test(
        "RT1 Input checks run before loading any model",
        arguments: [
            ("\u{1F34E}", 2048, "", true), ("\u{1F34E}", 2048, "a", false), ("x", 8193, "", false),
            (" ", 1, "", false), ("\0", 1, "", false), ("a\u{202E}b", 1, "", false), ("hello", 1, "", true),
        ])
    func input(symbol: String, count: Int, suffix: String, accepted: Bool) async {
        let service = LocalToolService { _ in throw LocalToolFailure.unavailable }
        let text = String(repeating: symbol, count: count) + suffix
        let expected = LocalToolResult.failure(accepted ? .unavailable : .invalid)
        #expect(await service.handle(.rewrite, text: text) == expected)
        #expect(await service.handle(.classify, text: text) == expected)
    }

    @Test("RT1 The live service requires registered resources for every operation")
    func missing() async {
        let service = LocalToolService(
            library: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        for tool in [LocalTool.rewrite, .classify, .embed] {
            #expect(await service.handle(tool, text: "hello") == .failure(.unavailable))
        }
    }

    @Test("RT2 Requests reuse one model and release it on switch and explicit unload")
    func reuse() async {
        let service = LocalToolService { _ in
            let token = UUID().uuidString
            return { _, _ in .text(token) }
        }
        let first = await service.handle(.rewrite, text: "one")
        #expect(await service.handle(.rewrite, text: "two") == first)
        #expect(await service.handle(.classify, text: "one") != first)
        #expect(await service.handle(.rewrite, text: "one") != first)
        await service.expireIdle()
        #expect(await service.resident == .rewrite)
        await service.expireIdle(at: .now + .seconds(91))
        #expect(await service.resident == nil)
    }

    @Test(
        "RT3 DD-03 Cancelled work drains before request classification can resume",
        arguments: [LocalTool.rewrite, .diagnoseDelivery])
    func cancellation(tool: LocalTool) async {
        let (wait, release) = AsyncStream.makeStream(of: Bool.self)
        defer { release.finish() }
        let (events, continuation) = AsyncStream.makeStream(of: Bool.self)
        let service = LocalToolService { _ in
            { operation, text in
                if operation == .classify { return .category("review") }
                if text == "pause" {
                    continuation.yield(true)
                    var iterator = wait.makeAsyncIterator()
                    _ = await iterator.next()
                }
                return .text(text)
            }
        }
        let first = Task { await service.handle(tool, text: "pause") }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        #expect(await service.handle(.classify, text: "busy") == .failure(.busy))
        first.cancel()
        #expect(await first.value == .failure(.cancelled))
        #expect(await service.resident == nil)
        #expect(await service.handle(.rewrite, text: "retry") == .text("retry"))
        #expect(await service.handle(.classify, text: "Review this") == .category("review"))
        continuation.finish()
    }
}
