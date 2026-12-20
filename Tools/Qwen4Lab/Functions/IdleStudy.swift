import CoreAI
import Foundation
import Meter

struct IdleStudy {
    let graph: SharedGraph
    let rows: RowTable
    let memory: Residency?

    private func request(
        _ tokens: [Int32], useMain: Bool, interruptAgainst: [Data]? = nil
    ) async throws -> [Data] {
        var state = try ProbeState(graph.prompt.descriptor)
        var history: [Int32] = []
        var answers: [Data] = []
        var ids = tokens[...]
        for position in 0..<6 {
            try Task.checkCancellation()
            let entry = position == 0 || useMain ? graph.prompt : graph.decode
            let positions = Array(0..<Int32(history.count + ids.count))
            let inputs = [
                "input_ids": try entry.vector("input_ids", ids),
                "position_ids": try entry.vector("position_ids", positions[...]),
                "ple_rows": try rows.read(ids: ids, previous: history),
            ]
            let logits = try await state.evaluate(entry, inputs)
            guard logits.strides.last == 1 && logits.interleaveLayout == nil else {
                throw Problem.invalid("Logit layout")
            }
            let chosen = logits.view(as: Float16.self).withUnsafePointer { pointer, _, _ in
                answers.append(Data(bytes: pointer, count: 248320 * MemoryLayout<Float16>.stride))
                return bestlogit(pointer, 248320)
            }
            guard chosen >= 0 else { throw Problem.invalid("Nonfinite result") }
            if let interruptAgainst, position == 1 {
                guard !answers.elementsEqual(interruptAgainst.prefix(2)) else {
                    throw Problem.invalid("Interruption fixture has no signal")
                }
                throw CancellationError()
            }
            history.append(contentsOf: ids)
            ids = [chosen][...]
        }
        return answers
    }

    func measure(_ tokens: [Int32]) async throws {
        let reference = try await request(tokens, useMain: false)
        guard try await request(tokens, useMain: true) == reference else {
            throw Problem.invalid("Warm-up mismatch")
        }
        do {
            _ = try await request(Array(tokens.reversed()), useMain: false, interruptAgainst: reference)
            throw Problem.invalid("Expected interruption")
        } catch is CancellationError {
            try Task.checkCancellation()
        }
        for (round, useMain) in [false, true, true, false].enumerated() {
            let gaps = [0, 1000, 1500, 2000, 3000, 5000, 6500]
            for gap in round < 2 ? gaps : Array(gaps.reversed()) {
                guard try await request(tokens, useMain: false) == reference else {
                    throw Problem.invalid("History leaked into the control")
                }
                let idle = ContinuousClock.now
                if gap > 0 { try await Task.sleep(for: .milliseconds(gap)) }
                let start = ContinuousClock.now
                let result = try await request(tokens, useMain: useMain)
                let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
                guard result == reference else { throw Problem.invalid("Recovery mismatch") }
                try memory?.capture("resume-\(round)-\(gap)")
                print(round, gap, useMain ? "main" : "split", (start - idle) / .milliseconds(1), elapsed)
                fflush(nil)
            }
        }
    }
}
