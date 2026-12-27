import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

struct MuseProgressTests {
    @Test("A partial reply starts only at the user header and waits for complete UTF-8")
    func body() throws {
        let codec = MuseInferenceCodecFake()
        var progress = MuseProgress()
        var tokens: [Int32] = []
        var seen: [String] = []
        let privateText: [Int32] = [32, 200023, 72, 73, 200007]
        for token in privateText + MuseFormat.reply + MuseFormat.recipient + [65, 195, 169, 66] {
            tokens.append(token)
            if let text = try progress.consume(tokens, codec: codec) { seen.append(text) }
        }
        #expect(seen == ["A", "A\u{e9}", "A\u{e9}B"])
        #expect(throws: MuseInferenceError.invalidPrediction) {
            try progress.consume(tokens + [200007], codec: codec)
        }
    }

    @Test("Progress is emitted during decoding even when the generation later exhausts its limit")
    func beforeStop() async throws {
        let seen = Mutex<[String]>([])
        let session = MuseSession(
            bundle: URL(filePath: "/fixture"), loadCodec: { _ in MuseInferenceCodecFake() },
            loadModel: { _ in MuseInferenceModelFake(output: MuseFormat.recipient + [65, 66]) })
        await #expect(throws: MuseInferenceError.incompleteResponse) {
            try await session.respond(
                history: [], prompt: "Q", effort: .xhigh, date: "2026-12-22", limit: 5,
                progress: { text in seen.withLock { $0.append(text) } })
        }
        #expect(seen.withLock { $0 } == ["A", "AB"])
        await session.close()
    }
}
