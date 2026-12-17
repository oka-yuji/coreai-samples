import Foundation

@MainActor
public enum ToolServer {
    public typealias Handler = @Sendable (String, String) async -> Data

    public static func run(
        expire: @escaping @Sendable () async -> Void,
        perform: @escaping Handler
    ) async -> Int32 {
        guard let requirement = ToolSignature.requirement() else { return 1 }
        let listener = NSXPCListener(machServiceName: ToolSignature.service)
        listener.setConnectionCodeSigningRequirement(requirement)
        return await serve(listener, clientRequirement: nil, expire: expire, perform: perform)
    }

    package static func runEmbedded(
        hostID: String, expire: @escaping @Sendable () async -> Void, perform: @escaping Handler
    ) async -> Int32 {
        guard pthread_main_np() != 0, let requirement = ToolSignature.requirement(for: hostID) else { return 1 }
        return await serve(.service(), clientRequirement: requirement, expire: expire, perform: perform)
    }

    private static func serve(
        _ listener: NSXPCListener, clientRequirement: String?,
        expire: @escaping @Sendable () async -> Void, perform: @escaping Handler
    ) async -> Int32 {
        let inbox = ToolInbox()
        let delegate = ToolListenerDelegate(inbox: inbox, clientRequirement: clientRequirement)
        listener.delegate = delegate
        defer {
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
            listener.activate()
            _ = await group.next()
            group.cancelAll()
        }
        return 0
    }
}
