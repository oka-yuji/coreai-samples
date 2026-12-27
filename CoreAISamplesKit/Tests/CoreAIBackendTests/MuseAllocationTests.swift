import Foundation
import Synchronization
import Testing

@testable import CoreAIBackend

@Suite(.timeLimit(.minutes(1)))
struct MuseAllocationTests {
    @Test("A short prompt needs the same state size in every window")
    func shortState() throws {
        for window in [MuseContextWindow.standard, .expanded, .maximum] {
            #expect(try window.capacity(inputCount: 170, limit: 4096) == 8192)
            #expect(try window.capacity(inputCount: 4097, limit: 4096) == 16_384)
            #expect(try window.capacity(inputCount: 16_383, limit: 2) == 32_768)
        }
    }

    @Test("Long states reserve enough space without rounding up to the next power of two")
    func longState() throws {
        let window = MuseContextWindow.maximum
        for boundary in stride(from: 32_768, to: window.rawValue, by: 2048) {
            for delta in [-1, 0, 1] {
                let needed = boundary + delta
                let size = try window.capacity(inputCount: needed - 4096, limit: 4096)
                #expect(size >= needed)
                #expect(size < needed + 2048)
                #expect(size <= window.rawValue)
            }
        }
        #expect(try window.capacity(inputCount: 1_044_480, limit: 4096) == window.rawValue)
    }

    @Test("The state budget rejects oversized buffers and excessive totals without arithmetic overflow")
    func budget() throws {
        let sizes = [8, 8, 2, 2]
        try MuseStateBudget.validate(sizes: sizes, maximumBuffer: 8, allocated: 4, recommended: 24)
        for (maximum, allocated) in [(7, 0), (8, 5), (8, 25)] {
            #expect(throws: MuseInferenceError.insufficientMemory) {
                try MuseStateBudget.validate(
                    sizes: sizes, maximumBuffer: maximum, allocated: allocated, recommended: 24)
            }
        }
        #expect(throws: MuseInferenceError.insufficientMemory) {
            try MuseStateBudget.validate(
                sizes: [.max, .max, 2, 2], maximumBuffer: .max, allocated: 0, recommended: .max)
        }
    }

    @Test("A refused allocation and a successful long turn leave the next short turn usable")
    func sequence() async throws {
        let model = MuseBudgetModel()
        let codec = MuseInferenceCodecFake { _, prompt, _, _ in
            Array(repeating: 1, count: prompt == "long" ? 32_768 : 170)
        }
        let session = MuseSession(
            bundle: URL(filePath: "/fixture/muse"), contextWindow: .maximum, loadCodec: { _ in codec },
            loadModel: { _ in model })
        func ask(_ prompt: String) async throws -> MuseAnswer {
            try await session.respond(history: [], prompt: prompt, effort: .xhigh, date: "2026-12-28", limit: 2)
        }
        #expect(try await ask("short").inputCount == 170)
        await #expect(throws: MuseInferenceError.insufficientMemory) { try await ask("long") }
        #expect(try await ask("long").inputCount == 32_768)
        #expect(try await ask("short").inputCount == 170)
        #expect(model.capacities.withLock { $0 } == [8192, 34_816, 34_816, 8192])
        await session.close()
    }
}
