import Foundation
import ToolContract
import ToolSharingHost

@MainActor
public final class CATInferenceClient {
    public typealias Receive = @MainActor (InferenceEvent) -> Void
    private let request: InferenceRequest
    private let timer = CATDeadline()
    private let directory: NSXPCConnection
    private var channel: NSXPCConnection?
    private var endpoint: InferenceEndpoint?
    private var receive: Receive?
    private var sent = false
    private var stopping = false
    private var sequence = 0

    init(request: InferenceRequest, connection: NSXPCConnection, receive: @escaping Receive) {
        self.request = request
        self.directory = connection
        self.receive = receive
    }

    @discardableResult
    public static func start(
        _ request: InferenceRequest, using destination: CATDestination = .shared,
        receive: @escaping Receive
    ) -> CATInferenceClient {
        let connection: NSXPCConnection
        switch destination {
        case .shared: connection = NSXPCConnection(machServiceName: ToolSignature.service)
        case .embedded(let service): connection = NSXPCConnection(serviceName: service)
        }
        let client = CATInferenceClient(request: request, connection: connection, receive: receive)
        do {
            try request.validate()
            guard let requirement = ToolSignature.requirement(for: destination.identifier) else {
                throw InferenceFailure.unauthorized
            }
            let data = try JSONEncoder().encode(request)
            guard data.count <= request.operation.requestBytes else { throw InferenceFailure.limitExceeded }
            client.connect(requirement: requirement, data: data)
        } catch {
            client.fail(error as? InferenceFailure ?? .invalid)
        }
        return client
    }

    public func cancel() {
        guard receive != nil, !stopping else { return }
        stopping = true
        guard sent, let endpoint else {
            fail(.cancelled)
            return
        }
        endpoint.cancel(request.id) { _ in }
    }

    private func connect(requirement: String, data: Data) {
        timer.schedule(timeout: request.timeoutSeconds + 15) { [self] in disconnected() }
        directory.remoteObjectInterface = NSXPCInterface(with: LocalToolEndpoint.self)
        guard let peer = proxy(directory, requirement: requirement) as? LocalToolEndpoint else {
            disconnected()
            return
        }
        peer.inferenceEndpoint { [weak self] endpoint in
            DispatchQueue.main.async { self?.open(endpoint, requirement: requirement, data: data) }
        }
    }

    private func proxy(_ connection: NSXPCConnection, requirement: String) -> Any {
        let failed: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { self?.disconnected() }
        }
        connection.setCodeSigningRequirement(requirement)
        connection.invalidationHandler = failed
        connection.interruptionHandler = failed
        connection.activate()
        return connection.remoteObjectProxyWithErrorHandler { @Sendable _ in failed() }
    }

    private func open(_ listener: NSXPCListenerEndpoint?, requirement: String, data: Data) {
        guard receive != nil else { return }
        guard let listener else {
            fail(.unsupported)
            return
        }
        let connection = NSXPCConnection(listenerEndpoint: listener)
        channel = connection
        connection.remoteObjectInterface = NSXPCInterface(with: InferenceEndpoint.self)
        guard let peer = proxy(connection, requirement: requirement) as? InferenceEndpoint else {
            disconnected()
            return
        }
        endpoint = peer
        peer.confirm { [weak self] version in
            DispatchQueue.main.async { self?.send(data, version: version) }
        }
    }

    private func send(_ data: Data, version: Int) {
        guard receive != nil, let endpoint else { return }
        guard version == request.version else {
            fail(.unsupported)
            return
        }
        sent = true
        endpoint.begin(data, withReply: callback)
    }

    private var callback: @Sendable (Data) -> Void {
        { [weak self] data in
            let event = try? InferenceJSON.decode(InferenceEvent.self, from: data)
            DispatchQueue.main.async { self?.accept(event) }
        }
    }

    func accept(_ event: InferenceEvent?) {
        guard let receive else { return }
        guard let event, event.version == request.version, event.id == request.id,
            event.sequence > sequence, event.sequence < Int.max, event.result.isValid(for: request.operation)
        else {
            fail(.invalidOutput)
            return
        }
        sequence = event.sequence
        if event.result.isFinal {
            finish(event)
        } else {
            if !stopping { receive(event) }
            endpoint?.next(request.id, after: sequence, withReply: callback)
        }
    }

    private func disconnected() {
        fail(sent ? .deliveryUnknown : (channel == nil ? .unsupported : .unauthorized))
    }

    private func fail(_ failure: InferenceFailure) {
        finish(InferenceEvent(id: request.id, sequence: sequence + 1, result: .failure(failure)))
    }

    private func finish(_ event: InferenceEvent) {
        guard let receive else { return }
        self.receive = nil
        timer.disable()
        endpoint = nil
        channel?.invalidate()
        directory.invalidate()
        receive(event)
    }
}
