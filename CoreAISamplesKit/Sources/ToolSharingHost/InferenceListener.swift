import Foundation

final class InferenceListener: NSObject, NSXPCListenerDelegate {
    let inbox = InferenceInbox()
    private let listener = NSXPCListener.anonymous()
    var endpoint: NSXPCListenerEndpoint { listener.endpoint }

    init?(identifier: String?) {
        guard let identifier, let requirement = ToolSignature.requirement(for: identifier) else { return nil }
        super.init()
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
        listener.activate()
    }

    func invalidate() { listener.invalidate() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        let peer = InferencePeer(inbox: inbox)
        connection.exportedInterface = NSXPCInterface(with: InferenceEndpoint.self)
        connection.exportedObject = peer
        connection.invalidationHandler = { peer.end() }
        connection.interruptionHandler = { peer.end() }
        connection.activate()
        return true
    }
}
