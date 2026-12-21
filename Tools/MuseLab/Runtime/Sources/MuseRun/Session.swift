import CoreAI
import Foundation

@MainActor
final class Session {
    let model: AIModel
    let main: Entry
    let fill: Entry

    static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    init(asset: URL) async throws {
        let start = Self.now()
        var options = SpecializationOptions.default
        options.expectFrequentReshapes = true
        model = try await AIModel.specialize(contentsOf: asset, options: options)
        let specialized = Self.now()
        main = try Entry(model, "main")
        fill = try Entry(model, "prefill")
        for name in main.d.stateNames {
            guard case .ndArray(let a) = main.d.stateDescriptor(of: name),
                case .ndArray(let b) = fill.d.stateDescriptor(of: name), a == b
            else { throw RunError.mismatch(name) }
        }
        try Event(kind: "ready", values: ["specialize": specialized - start, "load": Self.now() - specialized]).send()
    }

    func generate(_ request: Request) async throws -> Event {
        try request.validate()
        let start = Self.now()
        var cache = try Memory(main.d)
        var offset = 0
        var tokens: [Int32] = []
        var times: [Double] = []
        while let range = request.prefill(at: offset) {
            _ = try await cache.step(fill, request.ids[range], range.upperBound)
            offset = range.upperBound
        }
        let prefilled = Self.now()
        var input = request.ids[offset...]
        var stop: Int32?
        for step in 1...request.limit {
            offset += 1
            guard let output = try await cache.step(main, input, offset) else { throw RunError.mismatch("main") }
            let id = try Selection.next(output)
            if step == request.cancelAfter { withUnsafeCurrentTask { $0?.cancel() } }
            try Task.checkCancellation()
            if step == request.failAfter { throw RunError.injected }
            times.append(Self.now() - start)
            if Request.isStop(id) {
                stop = id
                break
            }
            guard Request.isText(id) else { throw RunError.mismatch("non-text token") }
            tokens.append(id)
            if request.stream == true { try Event(kind: "token", token: id).send() }
            input = [id][...]
        }
        try Task.checkCancellation()
        return Event(
            kind: "done", token: stop, tokens: tokens, reason: stop == nil ? "limit" : "stop",
            inputCount: request.ids.count, milliseconds: times,
            values: ["prefill": prefilled - start, "finish": Self.now() - start])
    }
}
