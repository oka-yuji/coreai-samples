import Foundation
import Testing

@testable import ToolSharingHost

@Suite(.timeLimit(.minutes(1)))
struct ToolServerTests {
    @Test("UI3 Invalid data, unsupported operations and unknown versions never reach the engine")
    func invalid() throws {
        for data in [
            Data(), Data(repeating: 32, count: 65_537),
            Data(#"{"version":1,"operation":"shell","text":"hello"}"#.utf8),
            Data(#"{"version":2,"operation":"rewrite","text":"hello"}"#.utf8),
        ] {
            #expect(ToolMessage.request(data) == nil)
        }
        let request = ToolMessage.request(Data(#"{"version":1,"operation":"rewrite","text":"hello"}"#.utf8))
        #expect(request?.text == "hello")
        let data = ToolMessage.success("draft")
        let reply = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(reply["version"] as? Int == 1 && reply["status"] as? String == "ok")
        #expect(reply["value"] as? String == "draft")
    }

    @Test("DD-01 Delivery diagnosis accepts valid version 1 text and rejects invalid input and versions")
    func deliveryRequest() throws {
        let data = Data(#"{"version":1,"operation":"diagnoseDelivery","text":"Archive failed."}"#.utf8)
        let request = try #require(ToolMessage.request(data))
        #expect(request.operation == "diagnoseDelivery")
        #expect(request.text == "Archive failed.")
        for invalid in [
            #"{"version":2,"operation":"diagnoseDelivery","text":"Archive failed."}"#,
            #"{"version":1,"operation":"diagnoseDelivery","text":" "}"#,
            #"{"version":1,"operation":"diagnoseDelivery","text":"a\u0000b"}"#,
        ] {
            #expect(ToolMessage.request(Data(invalid.utf8)) == nil)
        }
    }

    @Test(
        "SDK-1 Direct requests obey the UTF-8 and character limits before they enter the queue",
        arguments: [
            (2048, "", true), (2048, "a", false), (0, "  ", false), (0, "a\u{2066}b", false), (0, "a\0b", false),
        ])
    func requestText(symbols: Int, suffix: String, accepted: Bool) throws {
        let text = String(repeating: "\u{1F34E}", count: symbols) + suffix
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "operation": "rewrite", "text": text])
        #expect((ToolMessage.request(data) != nil) == accepted)
    }

    @Test("UI3 A disconnect cancels a suspended operation and the next connection can work")
    func cancellation() async throws {
        let (started, signal) = AsyncStream.makeStream(of: Bool.self)
        let (waiting, resume) = AsyncStream.makeStream(of: Bool.self)
        defer {
            signal.finish()
            resume.finish()
        }
        let inbox = ToolInbox()
        let first = ToolPeer(inbox: inbox)
        let data = Data(#"{"version":1,"operation":"rewrite","text":"one"}"#.utf8)
        let (replies, send) = AsyncStream.makeStream(of: Data.self)
        defer { send.finish() }
        first.perform(data) { send.yield($0) }
        var jobs = inbox.jobs.makeAsyncIterator()
        let job = try #require(await jobs.next())
        async let work: Void = inbox.process(job) { _, _ in
            signal.yield(true)
            var iterator = waiting.makeAsyncIterator()
            _ = await iterator.next()
            #expect(Task.isCancelled)
            return ToolMessage.success("stale")
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let second = ToolPeer(inbox: inbox)
        second.perform(data) { send.yield($0) }
        var output = replies.makeAsyncIterator()
        #expect(await output.next() == ToolMessage.error("busy"))
        first.end()
        await work
        let third = ToolPeer(inbox: inbox)
        third.perform(data) { send.yield($0) }
        let next = try #require(await jobs.next())
        await inbox.process(next) { _, _ in ToolMessage.success("fresh") }
        #expect(await output.next() == ToolMessage.success("fresh"))
    }
}
