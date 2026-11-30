import CoreAI

struct DraftRequest: Sendable {
    let anchor: Int32
    let position: Int
    let hiddenStates: [Float16]
    let count: Int
    let states: [String: NDArray]
}

struct DraftStateCopy: Sendable {
    let input: String
    let state: String
    let layer: Int?
    let window: Int?
}

struct SpeculativeGeneration: Sendable {
    var tokens: [Int32] = []
    var rounds = 0
    var draftedTokens = 0
    var acceptedTokens = 0
    var drafterTime = Duration.zero
    var verificationTime = Duration.zero
    var copyTime = Duration.zero
}

enum SpeculationError: Error, Equatable {
    case engineNotEmpty(tokens: Int)
}

extension Engine {
    static func acceptedDrafts(_ drafts: [Int32], tops: [Int32]) -> Int {
        zip(drafts, tops).prefix { $0 == $1 }.count
    }

    func generateSpeculatively(
        _ input: [Int32], maxTokens: Int, stopTokens: Set<Int32>, hiddenOutput: String, maxDrafts: Int,
        copies: [DraftStateCopy] = [], drafter: (DraftRequest) async throws -> [Int32],
        onToken: (Int32) -> Void = { _ in }, onLogits: ((Int32, [Float16]) -> Void)? = nil
    ) async throws -> SpeculativeGeneration {
        guard tokens.isEmpty else { throw SpeculationError.engineNotEmpty(tokens: tokens.count) }
        precondition(!input.isEmpty)
        guard input.count <= contextLimit else {
            throw EngineError.contextOverflow(needed: input.count, limit: contextLimit)
        }
        if input.count > 1 { try await prefill(Array(input.dropLast()), usePrefillFunction: false) }
        try await readProvisionally([input[input.count - 1]], outputs: [hiddenOutput])
        try keep(1)
        var result = SpeculativeGeneration()
        while true {
            let anchor = greedyToken()
            result.tokens.append(anchor)
            if let onLogits { onLogits(anchor, logits()) }
            onToken(anchor)
            if result.tokens.count >= maxTokens || stopTokens.contains(anchor) { return result }
            let wanted = min(maxDrafts, contextLimit - tokens.count - 1, maxTokens - result.tokens.count)
            var drafts: [Int32] = []
            if wanted >= 1 {
                let hidden = try output(hiddenOutput, row: 0)
                let copying = copies.isEmpty ? nil : ContinuousClock.now
                var states: [String: NDArray] = [:]
                for copy in copies {
                    if let window = copy.window, window < 1 { throw StateCopyError.noPositions }
                    let from = copy.window.map { max(0, tokens.count - $0) } ?? 0
                    states[copy.input] = try stateCopy(copy.state, layer: copy.layer, positions: from..<tokens.count)
                }
                if let copying { result.copyTime += ContinuousClock.now - copying }
                let request = DraftRequest(
                    anchor: anchor, position: tokens.count, hiddenStates: hidden, count: wanted, states: states)
                let start = ContinuousClock.now
                let proposed = try await drafter(request)
                result.drafterTime += ContinuousClock.now - start
                drafts = Array(proposed.prefix(wanted).prefix { $0 >= 0 && Int($0) < vocabSize })
                try Task.checkCancellation()
            }
            let start = ContinuousClock.now
            try await readProvisionally([anchor] + drafts, outputs: [hiddenOutput])
            result.verificationTime += ContinuousClock.now - start
            let tops = try drafts.indices.map { try provisionalToken(row: $0) }
            let accepted = Self.acceptedDrafts(drafts, tops: tops)
            result.rounds += 1
            result.draftedTokens += drafts.count
            result.acceptedTokens += accepted
            let first = result.tokens.count
            let end = drafts.prefix(accepted).indices.first {
                first + $0 + 1 >= maxTokens || stopTokens.contains(drafts[$0])
            }
            let returned = end.map { $0 + 1 } ?? accepted
            if Task.isCancelled {
                try discard()
                throw CancellationError()
            }
            let rows = try onLogits == nil ? [] : (0..<returned).map { try provisionalLogits(row: $0) }
            try keep(1 + (end ?? accepted))
            result.tokens += drafts.prefix(returned)
            if let onLogits { for (token, logits) in zip(drafts, rows) { onLogits(token, logits) } }
            result.tokens[first...].forEach(onToken)
            if end != nil { return result }
        }
    }
}
