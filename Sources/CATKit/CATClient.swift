import Foundation
import ToolSharingHost

@MainActor
public final class CATClient {
    public typealias Completion = @MainActor (CATResult) -> Void
    public typealias Cancel = @MainActor () -> Void

    private let connection: NSXPCConnection
    private var completion: Completion?

    private init(_ connection: NSXPCConnection, _ completion: @escaping Completion) {
        self.connection = connection
        self.completion = completion
    }

    public static func start(
        _ operation: CATOperation, text: String, using destination: CATDestination,
        completion: @escaping Completion
    ) -> Cancel {
        let server: String
        switch destination {
        case .shared: server = "com.coreai-samples.DemoApp"
        case .embedded(let service): server = service
        }
        guard let requirement = ToolSignature.requirement(for: server) else {
            completion(.failure(.disconnected))
            return {}
        }
        let connection: NSXPCConnection
        switch destination {
        case .shared: connection = NSXPCConnection(machServiceName: ToolSignature.service)
        case .embedded: connection = NSXPCConnection(serviceName: server)
        }
        connection.setCodeSigningRequirement(requirement)
        return send(operation, text: text, connection: connection, completion: completion)
    }

    static func send(
        _ operation: CATOperation, text: String, connection: NSXPCConnection,
        completion: @escaping Completion
    ) -> Cancel {
        guard let data = CATWire.encode(operation, text: text) else {
            connection.invalidate()
            completion(.failure(.invalid))
            return {}
        }
        let client = CATClient(connection, completion)
        client.begin(operation, data: data)
        return { client.end(nil) }
    }

    private func begin(_ operation: CATOperation, data: Data) {
        let failed: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.end(.failure(.disconnected)) }
        }
        connection.remoteObjectInterface = NSXPCInterface(with: LocalToolEndpoint.self)
        connection.interruptionHandler = failed
        connection.invalidationHandler = failed
        connection.activate()
        guard let peer = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in failed() }) as? LocalToolEndpoint
        else {
            end(.failure(.disconnected))
            return
        }
        peer.perform(data) { [self] reply in
            let result = CATWire.decode(reply, for: operation)
            DispatchQueue.main.async { self.end(result) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            self?.end(.failure(.timeout))
        }
    }

    private func end(_ result: CATResult?) {
        guard let completion else { return }
        self.completion = nil
        connection.invalidate()
        if let result { completion(result) }
    }
}
