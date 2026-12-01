import Testing

@testable import CoreAIBackend

@Suite struct SamplerTopKThenTopPTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let name: String
        let logits: [Float16]
        let temperature: Float
        let k: Int
        let p: Double
        let pool: [Int]
        let probabilities: [Double]

        var testDescription: String { name }
    }

    static let examples = [
        Example(
            name: "a tie at the k boundary", logits: [3, 2, 2, 2, 1, 0], temperature: 1, k: 2, p: 0.95,
            pool: [0, 1], probabilities: [0.73105858, 0.26894142]),
        Example(
            name: "a share of exactly p", logits: [1, 1, 1, 1, 0, 0, -1], temperature: 1, k: 4, p: 0.5,
            pool: [0, 1], probabilities: [0.5, 0.5]),
        Example(
            name: "a share of exactly p at temperature 0.7", logits: [1, 1, 1, 1, 0, 0, -1], temperature: 0.7, k: 4,
            p: 0.75, pool: [0, 1, 2], probabilities: [1.0 / 3, 1.0 / 3, 1.0 / 3]),
        Example(
            name: "a k above the vocabulary", logits: [2, 1.5, 1, 0.5, 0, -0.5], temperature: 1, k: 10, p: 0.9,
            pool: [0, 1, 2, 3], probabilities: [0.45505423, 0.27600434, 0.16740510, 0.10153632]),
        Example(
            name: "a p of 1", logits: [2, 1, 0.5, 0, -1, -2, -3, -4], temperature: 0.7, k: 5, p: 1,
            pool: [0, 1, 2, 3, 4], probabilities: [0.70019842, 0.16780328, 0.08214669, 0.04021423, 0.00963738]),
        Example(
            name: "a k of 1", logits: [0.5, 3, 1, 3.25, 2, 0], temperature: 1, k: 1, p: 0.5,
            pool: [3], probabilities: [1]),
        Example(
            name: "unordered logits at temperature 0.7", logits: [1.5, 2.5, 0.25, 2, -1, 0.75, 1, -0.5],
            temperature: 0.7, k: 6, p: 0.8, pool: [1, 3, 0], probabilities: [0.57830455, 0.28310417, 0.13859128]),
        Example(
            name: "candidates far below the top token", logits: [10, 0, 0, -10, -10, -10], temperature: 1, k: 3, p: 1,
            pool: [0, 1, 2], probabilities: [0.99990921, 0.000045395808, 0.000045395808]),
    ]

    @Test(
        "Top-k then top-p keeps the k most probable tokens, with ties in id order, then the most probable of them until their share of the k tokens reaches p, and draws one of them with one random number",
        arguments: examples)
    func candidatesAndProbabilities(_ example: Example) {
        let seed: UInt64 = 9
        var sampler = Sampler(mode: .topKThenTopP(example.k, example.p), temperature: example.temperature, seed: seed)
        let token = example.logits.withUnsafeBufferPointer { sampler.next($0) }
        let weights = sampler.pool.map { Double(sampler.scratch[$0]) }
        let mass = weights.reduce(0, +)
        #expect(sampler.pool == example.pool)
        #expect(weights.count == example.probabilities.count)
        #expect(zip(weights, example.probabilities).allSatisfy { abs($0 / mass - $1) < 1e-6 })
        #expect(sampler.pool.contains(Int(token)))
        #expect(sampler.random.state == seed &+ 0x9E37_79B9_7F4A_7C15)
    }
}
