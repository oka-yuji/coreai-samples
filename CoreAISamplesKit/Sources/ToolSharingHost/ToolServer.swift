import Foundation
import ToolContract

@MainActor
public enum ToolServer {
    public typealias Infer = @Sendable (InferenceRequest, @escaping @Sendable (String) -> Void) async -> InferenceResult
    public typealias Reporting = @Sendable (InferenceRequest, InferenceUpdates) async -> InferenceResult
    public typealias Handler = @Sendable (String, String) async -> Data

    public static func run(
        inference: InferenceIntegration? = nil,
        expire: @escaping @Sendable () async -> Void,
        perform: @escaping Handler
    ) async -> Int32 {
        guard let requirement = ToolSignature.requirement() else { return 1 }
        let listener = NSXPCListener(machServiceName: ToolSignature.service)
        listener.setConnectionCodeSigningRequirement(requirement)
        return await serve(listener, clientRequirement: nil, inference: inference, expire: expire, perform: perform)
    }

    package static func runEmbedded(
        hostID: String, inference: InferenceIntegration? = nil, expire: @escaping @Sendable () async -> Void,
        perform: @escaping Handler
    ) async -> Int32 {
        guard pthread_main_np() != 0, let requirement = ToolSignature.requirement(for: hostID) else { return 1 }
        return await serve(
            .service(), clientRequirement: requirement, inference: inference?.client == hostID ? inference : nil,
            expire: expire, perform: perform)
    }

    static func pressureSignals(from source: any DispatchSourceProtocol) -> AsyncStream<Void> {
        let (signals, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        source.setEventHandler { @Sendable in continuation.yield(()) }
        return signals
    }

    private static func serve(
        _ listener: NSXPCListener, clientRequirement: String?, inference: InferenceIntegration?,
        expire: @escaping @Sendable () async -> Void, perform: @escaping Handler
    ) async -> Int32 {
        let inbox = ToolInbox()
        let bridge = InferenceListener(identifier: inference?.client)
        let delegate = ToolListenerDelegate(
            inbox: inbox, clientRequirement: clientRequirement, endpoint: bridge?.endpoint)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
        let signals = pressureSignals(from: pressure)
        pressure.activate()
        listener.delegate = delegate
        defer {
            pressure.cancel()
            bridge?.invalidate()
            listener.invalidate()
            withExtendedLifetime(delegate) {}
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    await expire()
                }
            }
            group.addTask {
                for await job in inbox.jobs {
                    await inbox.process(job, perform: perform)
                }
            }
            if let inference, let queue = bridge?.inbox {
                group.addTask {
                    for await job in queue.jobs {
                        await queue.process(job, perform: inference.perform, release: inference.release)
                    }
                }
                group.addTask {
                    for await _ in signals {
                        queue.pressure()
                        await inference.release()
                    }
                }
            }
            listener.activate()
            _ = await group.next()
            group.cancelAll()
        }
        return 0
    }
}
