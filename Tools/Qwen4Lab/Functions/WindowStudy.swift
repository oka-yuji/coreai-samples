import CoreAI
import Foundation
import Meter

struct WindowStudy {
    let graph: SharedGraph
    let rows: RowTable

    private func call(
        _ entry: GraphEntry, _ state: inout ProbeState, _ history: inout [Int32], _ tokens: [Int32]
    ) async throws -> (ids: [Int32], scores: Data) {
        try Task.checkCancellation()
        let positions = Array(0..<Int32(history.count + tokens.count))
        let inputs = [
            "input_ids": try entry.vector("input_ids", tokens[...]),
            "position_ids": try entry.vector("position_ids", positions[...]),
            "ple_rows": try rows.read(ids: tokens[...], previous: history),
        ]
        let output = try await state.evaluate(entry, inputs)
        guard output.strides.last == 1, output.interleaveLayout == nil, output.strides[1] >= 248320 else {
            throw Problem.invalid("Invalid verification layout")
        }
        let result = output.view(as: Float16.self).withUnsafePointer { pointer, dims, strides in
            let ids = (0..<dims[1]).map { bestlogit(pointer.advanced(by: $0 * strides[1]), 248320) }
            let scores = Data(bytes: pointer.advanced(by: (dims[1] - 1) * strides[1]), count: 248320 * 2)
            return (ids, scores)
        }
        guard result.0.allSatisfy({ $0 >= 0 }) else { throw Problem.invalid("Nonfinite predictions") }
        history.append(contentsOf: tokens)
        return result
    }

    private func restore(_ input: [Int32], _ prefix: [Int32]) async throws -> (ProbeState, [Int32], Int32) {
        var state = try ProbeState(graph.prompt.descriptor)
        var history = [Int32]()
        var current = try await call(graph.prompt, &state, &history, input).ids[0]
        for token in prefix {
            guard current == token else { throw Problem.invalid("Prefix mismatch") }
            current = try await call(graph.prompt, &state, &history, [token]).ids[0]
        }
        return (state, history, current)
    }

    private func check(
        _ verifier: GraphEntry, _ input: [Int32], _ sequence: DraftSequence,
        _ offset: Int, _ window: [Int32], _ kind: String
    ) async throws {
        var count = 0
        var complete = false
        defer {
            if !complete {
                let reason =
                    "kind=\(kind) offset=\(offset) width=\(window.count) consumed=\(count) confirmed=\(max(0, count-1))\n"
                FileHandle.standardError.write(Data(reason.utf8))
            }
        }
        let prefix = Array(sequence.expected.prefix(offset))
        var (temporary, scratch, token) = try await restore(input, prefix)
        guard token == window[0] else { throw Problem.invalid("Wrong anchor") }
        let save = ContinuousClock.now
        var state = try temporary.snapshot(graph.prompt.descriptor)
        var history = scratch
        var head = token
        let start = ContinuousClock.now
        let snapshotMS = (start - save) / .milliseconds(1)
        let proposals = try await call(verifier, &temporary, &scratch, window).ids
        let verificationMS = (ContinuousClock.now - start) / .milliseconds(1)
        let begin = ContinuousClock.now
        if kind != "interrupt" {
            for i in window.indices {
                guard head == window[i] else { throw Problem.invalid("Unconfirmed input") }
                head = try await call(graph.prompt, &state, &history, [head]).ids[0]
                count += 1
                guard i + 1 < window.count, head == proposals[i], head == window[i + 1],
                    head != 248044, head != 248046
                else { break }
            }
        }
        let replayMS = (ContinuousClock.now - begin) / .milliseconds(1)
        let accepted = max(0, count - 1)
        let restored = Array(sequence.expected.prefix(offset + count))
        guard history == input + restored, head == sequence.expected[offset + count] else {
            throw Problem.invalid("Accepted suffix differs from target")
        }
        var (control, reference, next) = try await restore(input, restored)
        let desc = graph.prompt.descriptor
        guard head == next, reference == history, try state.fixedBytes(desc) == control.fixedBytes(desc) else {
            throw Problem.invalid("State after replay")
        }
        let actual = try await call(graph.prompt, &state, &history, [head])
        let expected = try await call(graph.prompt, &control, &reference, [next])
        guard actual.scores == expected.scores, try state.fixedBytes(desc) == control.fixedBytes(desc) else {
            throw Problem.invalid("Next input mismatch")
        }
        print(kind, offset, window.count, accepted, count, verificationMS, replayMS, snapshotMS)
        fflush(nil)
        complete = true
    }

    func measure(_ input: [Int32], _ sequence: DraftSequence) async throws {
        try sequence.validate()
        for width in 2...3 {
            let entry = try GraphEntry(graph.model, "verify", matching: graph.prompt.descriptor, positions: width)
            for offset in 0..<(sequence.expected.count - width) {
                let anchor = sequence.expected[offset]
                let draft = [anchor, sequence.first[offset], sequence.second[offset]]
                let correct = Array(sequence.expected[offset..<(offset + width)])
                var partial = correct
                partial[width - 1] = (partial[width - 1] + 1) % 248044
                try await check(entry, input, sequence, offset, Array(draft.prefix(width)), "mtp")
                try await check(entry, input, sequence, offset, partial, "forced")
                try await check(entry, input, sequence, offset, correct, "matched")
                try await check(entry, input, sequence, offset, correct, "interrupt")
            }
        }
    }
}
