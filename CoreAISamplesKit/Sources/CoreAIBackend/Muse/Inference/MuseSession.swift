import Foundation

public actor MuseSession {
    private let contextWindow: MuseContextWindow
    private let bundle: URL
    private let loadCodec: @Sendable (URL) async throws -> any MuseCoding
    private let loadModel: @Sendable (URL) async throws -> any MuseModel
    private let onCloseWaiting: @Sendable () -> Void
    private var codec: (any MuseCoding)?
    private var model: (any MuseModel)?
    private var prefix: MusePrefix?
    private var busy = false
    private var isClosed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(bundle: URL) {
        self.init(bundle: bundle, contextWindow: .standard)
    }

    public init(bundle: URL, contextWindow: MuseContextWindow) {
        self.init(
            bundle: bundle, contextWindow: contextWindow,
            loadCodec: { try await MuseCodec.load(bundle: $0) },
            loadModel: { try await MuseGraph(bundle: $0) })
    }

    init(
        bundle: URL, contextWindow: MuseContextWindow = .standard,
        loadCodec: @escaping @Sendable (URL) async throws -> any MuseCoding,
        loadModel: @escaping @Sendable (URL) async throws -> any MuseModel,
        onCloseWaiting: @escaping @Sendable () -> Void = {}
    ) {
        self.bundle = bundle
        self.contextWindow = contextWindow
        self.loadCodec = loadCodec
        self.loadModel = loadModel
        self.onCloseWaiting = onCloseWaiting
    }

    public func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int
    ) async throws -> MuseAnswer {
        try await respond(
            history: history, prompt: prompt, effort: effort, date: date, limit: limit, inputProgress: nil)
    }

    public func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        progress: (@Sendable (String) -> Void)?
    ) async throws -> MuseAnswer {
        try await respond(
            history: history, prompt: prompt, effort: effort, date: date, limit: limit, inputProgress: nil,
            progress: progress)
    }

    public func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        inputProgress: (@Sendable (MuseInputProgress) -> Void)?, progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> MuseAnswer {
        try await respond(
            history: history, prompt: prompt, effort: effort, date: date, limit: limit, continuation: nil,
            inputProgress: inputProgress, progress: progress)
    }

    package func respond(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        continuation: MuseContinuation?, inputProgress: (@Sendable (MuseInputProgress) -> Void)?,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> MuseAnswer {
        guard !isClosed else { throw MuseInferenceError.closed }
        guard !busy else { throw MuseInferenceError.busy }
        busy = true
        defer { finish() }
        do {
            try Task.checkCancellation()
            guard (1...4096).contains(limit) else { throw MuseInferenceError.invalidLimit }
            inputProgress?(.preparing)
            try checkActive()
            let response = try await run(
                history: history, prompt: prompt, effort: effort, date: date, limit: limit,
                continuation: contextWindow == .maximum ? continuation : nil,
                inputProgress: inputProgress, progress: progress)
            try checkActive()
            return response
        } catch {
            prefix = nil
            if isClosed || Task.isCancelled || error is CancellationError {
                model = nil
                throw CancellationError()
            }
            switch error as? MuseInferenceError {
            case .invalidRequest, .contextExceeded, .incompleteResponse, .repeatedPrediction, .emptyAnswer: break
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

    private func takePrefix(
        _ link: MuseContinuation?, ids: [Int32], capacity: Int, date: String, effort: MuseEffort
    ) -> MusePrefix? {
        defer { prefix = nil }
        guard let link, let prefix,
            prefix.accepts(link, input: ids, capacity: capacity, date: date, effort: effort)
        else { return nil }
        return prefix
    }

    private func run(
        history: [MuseTurn], prompt: String, effort: MuseEffort, date: String, limit: Int,
        continuation: MuseContinuation?,
        inputProgress: (@Sendable (MuseInputProgress) -> Void)?, progress: (@Sendable (String) -> Void)?
    ) async throws -> MuseAnswer {
        if codec == nil {
            codec = try await loadCodec(bundle)
            try checkActive()
        }
        guard let codec else { throw MuseInferenceError.invalidModel }
        let ids = try codec.encode(history: history, prompt: prompt, effort: effort, date: date)
        try checkActive()
        let capacity = try contextWindow.capacity(inputCount: ids.count, limit: limit)
        guard !ids.isEmpty, ids.allSatisfy(Self.isText) else { throw MuseInferenceError.invalidRequest }
        if model == nil {
            model = try await loadModel(bundle)
            try checkActive()
        }
        guard let model else { throw MuseInferenceError.invalidModel }
        var state: any MuseDecoding
        var start = 0
        if let previous = takePrefix(
            history.isEmpty ? nil : continuation, ids: ids, capacity: capacity, date: date, effort: effort)
        {
            start = previous.position
            state = previous.state
        } else {
            state = try model.makeState(capacity: capacity)
        }
        try checkActive()
        inputProgress?(.reading(processed: start, total: ids.count))
        let last = ids.count - 1
        let checkpoint = continuation != nil && last >= 4096 ? last / 2048 * 2048 : -1
        var saved = false
        while start < last {
            if start == checkpoint { saved = state.preserve() }
            try checkActive()
            let end = start + MuseContextWindow.prefillCount(at: start, until: last)
            guard try await state.evaluate(ids[start..<end], endingAt: end, prefill: true) == nil else {
                throw MuseInferenceError.invalidModel
            }
            try checkActive()
            start = end
            if end.isMultiple(of: 2048) || end == last {
                inputProgress?(.reading(processed: end, total: ids.count))
            }
        }
        if last == checkpoint { saved = state.preserve() }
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
            if index == 0 {
                inputProgress?(.reading(processed: ids.count, total: ids.count))
                try checkActive()
                inputProgress?(.generating)
                try checkActive()
            }
            if token == 200001 || token == 200008 {
                let text = try codec.answer(tokens: tokens, stop: token)
                if let continuation, saved, state.rewind(to: checkpoint) {
                    prefix = MusePrefix(
                        id: continuation.retain, input: ids, position: checkpoint, capacity: capacity, date: date,
                        effort: effort, state: state)
                }
                return MuseAnswer(text: text, inputCount: ids.count, outputCount: tokens.count)
            }
            guard Self.isText(token) else { throw MuseInferenceError.invalidPrediction }
            tokens.append(token)
            if let progress, let text = try partial.consume(tokens, codec: codec) { progress(text) }
            next = token
        }
        throw MuseGenerationEnd.exhausted(tokens)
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
        prefix = nil
        model = nil
        codec = nil
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}
