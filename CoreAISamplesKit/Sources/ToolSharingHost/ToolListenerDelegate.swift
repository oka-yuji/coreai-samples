import Foundation

final class ToolListenerDelegate: NSObject, NSXPCListenerDelegate {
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
