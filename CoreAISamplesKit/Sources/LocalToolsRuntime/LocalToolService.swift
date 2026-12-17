import Foundation

public enum LocalTool: String, Sendable {
    case rewrite
    case classify
    case embed

    var modelID: String {
        switch self {
        case .rewrite: "qwen3.8-27b"
        case .classify: "jev-27b"
        case .embed: "embeddinggemma2"
        }
    }
}

public enum LocalToolFailure: String, Error, Sendable {
    case unavailable
    case invalid
    case busy
    case cancelled
    case failed
}

public enum LocalToolResult: Equatable, Sendable {
    case text(String)
    case category(String)
    case vector([Float])
    case failure(LocalToolFailure)
}

public actor LocalToolService {
    typealias Run = @Sendable (String) async throws -> LocalToolResult
    typealias Load = @Sendable (LocalTool) async throws -> Run

    private let load: Load
    private var loaded: (tool: LocalTool, run: Run)?
    private var busy = false
    private var expiry: ContinuousClock.Instant?
    var resident: LocalTool? { loaded?.tool }

    init(load: @escaping Load) {
        self.load = load
    }

    public init(library: URL) {
        self.load = { try await LiveTools.load($0, library: library) }
    }

    public func handle(_ tool: LocalTool, text: String) async -> LocalToolResult {
        guard !busy else { return .failure(.busy) }
        guard Self.valid(text) else { return .failure(.invalid) }
        busy = true
        defer { busy = false }
        expiry = nil
        do {
            try Task.checkCancellation()
            if loaded?.tool != tool {
                loaded = nil
                loaded = (tool, try await load(tool))
            }
            try Task.checkCancellation()
            guard let run = loaded?.run else { throw LocalToolFailure.unavailable }
            let result = try await run(text)
            try Task.checkCancellation()
            expiry = .now + .seconds(90)
            return result
        } catch {
            loaded = nil
            if Task.isCancelled || error is CancellationError { return .failure(.cancelled) }
            return .failure(error as? LocalToolFailure ?? .failed)
        }
    }

    public func expireIdle(at now: ContinuousClock.Instant = .now) {
        if let expiry, now >= expiry { unload() }
    }

    func unload() {
        guard !busy else { return }
        expiry = nil
        loaded = nil
    }

    static func valid(_ text: String) -> Bool {
        text.utf8.count <= 8192 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.unicodeScalars.contains {
                ($0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value))
                    || $0.properties.isBidiControl
            }
    }
}
