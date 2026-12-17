import Foundation

public enum ToolServer {
    public typealias Handler = @Sendable (String, String) async -> Data

    public static func run(
        expire: @escaping @Sendable () async -> Void,
        perform: @escaping Handler
    ) async -> Int32 {
        guard let requirement = ToolSignature.requirement() else { return 1 }
        let inbox = ToolInbox()
        let delegate = ListenerDelegate(inbox: inbox)
        let listener = NSXPCListener(machServiceName: ToolSignature.service)
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = delegate
        listener.activate()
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
            for await job in inbox.jobs {
                await inbox.process(job, perform: perform)
            }
            group.cancelAll()
        }
        return 0
    }
}

private final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    let inbox: ToolInbox

    init(inbox: ToolInbox) { self.inbox = inbox }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        let peer = ToolPeer(inbox: inbox)
        connection.exportedInterface = NSXPCInterface(with: LocalToolEndpoint.self)
        connection.exportedObject = peer
        connection.invalidationHandler = { peer.end() }
        connection.interruptionHandler = { peer.end() }
        connection.activate()
        return true
    }
}
