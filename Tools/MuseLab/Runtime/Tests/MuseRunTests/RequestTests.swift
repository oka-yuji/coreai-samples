import Foundation
import Testing

@testable import MuseRun

struct RequestTests {
    @Test("Requests outside the vocabulary or the supported length fail before inference.")
    func invalidInput() {
        for ids: [Int32] in [[], [-1], [200091], [200092], [202048], Array(repeating: 1, count: 8192)] {
            #expect(throws: RunError.self) { try Request(ids: ids, limit: 1).validate() }
        }
        for limit in [0, -1, Int.max] {
            #expect(throws: RunError.self) { try Request(ids: [1], limit: limit).validate() }
        }
        for chunk in [0, -1, 2049] {
            #expect(throws: RunError.self) { try Request(ids: [1], limit: 1, chunk: chunk).validate() }
        }
    }

    @Test("Each block fits the ring and the last prompt position stays available for the main function.")
    func window() throws {
        for n in [1, 127, 128, 129, 2047, 2048, 2049, 2050, 4097, 8191] {
            for chunk in [1, 127, 128, 512, 2048] {
                let request = Request(ids: Array(repeating: 202047, count: n), limit: 1, chunk: chunk)
                try request.validate()
                var offset = 0
                while let block = request.prefill(at: offset) {
                    try #require(block.lowerBound == offset && !block.isEmpty && block.count <= chunk)
                    try #require(offset % 2048 + block.count <= 2048)
                    offset = block.upperBound
                }
                #expect(offset == n - 1)
            }
        }
    }

    @Test("Only the two generation terminators stop output before the body is emitted.")
    func stops() throws {
        for id: Int32 in [200001, 200008] {
            var result = Prediction()
            let first = try result.append(1010)
            let last = try result.append(id)
            #expect(first && !last)
            #expect(result.stop == id)
            #expect(result.tokens == [1010])
            #expect(throws: RunError.generationFinished) { try result.append(7) }
            #expect(result.tokens == [1010])
        }
        var invalid = Prediction()
        for id: Int32 in [200091, 200092, -1, 202048] {
            #expect(throws: RunError.unsupportedPrediction(id)) { try invalid.append(id) }
            #expect(throws: RunError.invalidRequest) { try Request(ids: [id], limit: 1).validate() }
        }
        #expect(invalid.tokens.isEmpty)
        #expect(Request.isStop(200001))
        #expect(Request.isStop(200008))
        #expect(!Request.isStop(200018))
        #expect(!Request.isStop(200000))
    }

    @Test("Nonfinite scores cannot produce a token and ties pick the first index.")
    func selection() throws {
        try [Float16(-3), 2, 2].withUnsafeBufferPointer { scores in
            let selected = try Selection.greedy(scores)
            #expect(selected == 1)
        }
        for invalid in [Float16.nan, .infinity, -.infinity] {
            _ = [1, invalid, 3].withUnsafeBufferPointer { scores in
                #expect(throws: RunError.self) { try Selection.greedy(scores) }
            }
        }
    }
}
