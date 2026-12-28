public struct InferenceUpdates: Sendable {
    private let emit: @Sendable (InferenceResult) -> Void

    package init(_ emit: @escaping @Sendable (InferenceResult) -> Void) {
        self.emit = emit
    }

    public func callAsFunction(_ text: String) {
        emit(.partial(text: text))
    }

    public func report(_ phase: InferencePhase, processed: Int? = nil, total: Int? = nil) {
        emit(.progress(phase: phase, processed: processed, total: total))
    }
}
