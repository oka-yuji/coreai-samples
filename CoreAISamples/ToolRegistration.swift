import ModelLibraryFeature
import ServiceManagement
import ToolSharingHost

@MainActor
enum ToolRegistration {
    static func run(_ action: ToolSharing.Effect, send: (ToolSharing.Action) -> Void) async {
        guard ToolSignature.requirement() != nil else {
            send(.finished(action, .unsigned, false))
            return
        }
        let agent = SMAppService.agent(plistName: ToolSignature.service + ".plist")
        var failed = false
        do {
            switch action {
            case .inspect: break
            case .enable: try agent.register()
            case .disable: try await agent.unregister()
            case .settings: SMAppService.openSystemSettingsLoginItems()
            }
        } catch { failed = true }
        let status: ToolSharing.Status =
            switch agent.status {
            case .enabled: .on
            case .requiresApproval: .approval
            case .notRegistered, .notFound: .off
            default: .unavailable
            }
        send(.finished(action, status, failed))
    }
}
