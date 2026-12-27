import Foundation

public actor MuseSession {
    static let contextLimit = 32_768
    private let bundle: URL
    private let loadCodec: @Sendable (URL) async throws -> any MuseCoding
    private let loadModel: @Sendable (URL) async throws -> any MuseModel
    private let onCloseWaiting: @Sendable () -> Void
    private var codec: (any MuseCoding)?
    private var model: (any MuseModel)?
    private var busy = false
    private var isClosed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(bundle: URL) {
        self.init(
            bundle: bundle,
            loadCodec: { try await MuseCodec.load(bundle: $0) },
            loadModel: { try await MuseGraph(bundle: $0) })
    }

    init(
        bundle: URL, loadCodec: @escaping @Sendable (URL) async throws -> any MuseCoding,
        loadModel: @escaping @Sendable (URL) async throws -> any MuseModel,
        onCloseWaiting: @escaping @Sendable () -> Void = {}
    ) {
        self.bundle = bundle
        self.loadCodec = loadCodec
        self.loadModel = loadModel
        self.onCloseWaiting = onCloseWaiting
    }

    public func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int
    ) async throws -> MuseAnswer {
        try await respond(history: history, prompt: prompt, effort: effort, date: date, limit: limit, progress: nil)
    }

    public func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> MuseAnswer {
        try Task.checkCancellation()
        guard !isClosed else { throw MuseInferenceError.closed }
        guard !busy else { throw MuseInferenceError.busy }
        guard (1...4096).contains(limit) else { throw MuseInferenceError.invalidLimit }
        busy = true
        defer { finish() }
        do {
            let response = try await run(
                history: history, prompt: prompt, effort: effort, date: date, limit: limit, progress: progress)
            try checkActive()
            return response
        } catch {
            if isClosed || Task.isCancelled || error is CancellationError {
                model = nil
                throw CancellationError()
            }
            switch error as? MuseInferenceError {
            case .invalidRequest, .contextExceeded, .incompleteResponse: break
            default: model = nil
            }
            throw error
        }
    }

    public func close() async {
        isClosed = true
        if busy {
            onCloseWaiting()
            await withCheckedContinuation { waiters.append($0) }
        } else {
            release()
        }
    }

    private func run(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> MuseAnswer {
        if codec == nil {
            codec = try await loadCodec(bundle)
            try checkActive()
        }
        guard let codec else { throw MuseInferenceError.invalidModel }
        let ids = try codec.encode(history: history, prompt: prompt, effort: effort, date: date)
        try checkActive()
        guard ids.count <= Self.contextLimit - limit else { throw MuseInferenceError.contextExceeded }
        guard !ids.isEmpty, ids.allSatisfy(Self.isText) else { throw MuseInferenceError.invalidRequest }
        if model == nil {
            model = try await loadModel(bundle)
            try checkActive()
        }
        guard let model else { throw MuseInferenceError.invalidModel }
        let needed = ids.count + limit
        let capacity = needed <= 8192 ? 8192 : (needed <= 16_384 ? 16_384 : Self.contextLimit)
        var state = try model.makeState(capacity: capacity)
        var start = 0
        let last = ids.count - 1
        while start < last {
            try checkActive()
            let end = min(start + 128, start + 2048 - start % 2048, last)
            guard try await state.evaluate(ids[start..<end], endingAt: end, prefill: true) == nil else {
                throw MuseInferenceError.invalidModel
            }
            start = end
        }
        var partial = MuseProgress()
        var next = ids[last]
        var tokens: [Int32] = []
        tokens.reserveCapacity(limit)
        for index in 0..<limit {
            try checkActive()
            guard let token = try await state.evaluate([next][...], endingAt: ids.count + index, prefill: false) else {
                throw MuseInferenceError.invalidModel
            }
            try checkActive()
            if token == 200001 || token == 200008 {
                let text = try codec.answer(tokens: tokens, stop: token)
                return MuseAnswer(text: text, inputCount: ids.count, outputCount: tokens.count)
            }
            guard Self.isText(token) else { throw MuseInferenceError.invalidPrediction }
            tokens.append(token)
            if let progress, let text = try partial.consume(tokens, codec: codec) { progress(text) }
            next = token
        }
        throw MuseInferenceError.incompleteResponse
    }

    private static func isText(_ token: Int32) -> Bool {
        (0..<202048).contains(token) && token != 200091 && token != 200092
    }

    private func checkActive() throws {
        guard !isClosed else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func finish() {
        busy = false
        if isClosed { release() }
    }

    private func release() {
        model = nil
        codec = nil
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
