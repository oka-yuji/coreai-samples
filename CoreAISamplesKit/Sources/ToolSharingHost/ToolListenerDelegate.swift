import Foundation

final class ToolListenerDelegate: NSObject, NSXPCListenerDelegate {
    let inbox: ToolInbox

    let clientRequirement: String?

    private let endpoint: NSXPCListenerEndpoint?

    init(inbox: ToolInbox, clientRequirement: String? = nil, endpoint: NSXPCListenerEndpoint? = nil) {
        self.endpoint = endpoint
        self.inbox = inbox
        self.clientRequirement = clientRequirement
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        if let clientRequirement { connection.setCodeSigningRequirement(clientRequirement) }
        let peer = ToolPeer(inbox: inbox, endpoint: endpoint)
        connection.exportedInterface = NSXPCInterface(with: LocalToolEndpoint.self)
        connection.exportedObject = peer
        connection.invalidationHandler = { peer.end() }
        connection.interruptionHandler = { peer.end() }
        connection.activate()
        return true
    }
}
