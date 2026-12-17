import Foundation
import Testing

@testable import LocalToolsRuntime

struct LocalToolServiceTests {
    @Test("RT1 Input checks run before loading any model")
    func input() async {
        let service = LocalToolService { _ in throw LocalToolFailure.unavailable }
        for text in [" ", "\0", String(repeating: "x", count: 8193)] {
            #expect(await service.handle(.rewrite, text: text) == .failure(.invalid))
        }
        #expect(await service.handle(.classify, text: "hello") == .failure(.unavailable))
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
            return { _ in .text(token) }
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

    @Test("RT3 Cancelled work drains before accepting a retry")
    func cancellation() async {
        let (wait, release) = AsyncStream.makeStream(of: Bool.self)
        defer { release.finish() }
        let (events, continuation) = AsyncStream.makeStream(of: Bool.self)
        let service = LocalToolService { _ in
            { text in
                if text == "pause" {
                    continuation.yield(true)
                    var iterator = wait.makeAsyncIterator()
                    _ = await iterator.next()
                }
                return .text(text)
            }
        }
        let first = Task { await service.handle(.rewrite, text: "pause") }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        #expect(await service.handle(.rewrite, text: "busy") == .failure(.busy))
        first.cancel()
        #expect(await first.value == .failure(.cancelled))
        #expect(await service.resident == nil)
        #expect(await service.handle(.rewrite, text: "retry") == .text("retry"))
        continuation.finish()
    }
}
