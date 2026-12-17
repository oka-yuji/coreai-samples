import FeatureStore
import ModelLibraryFeature
import ServiceManagement
import SwiftUI
import ToolSharingHost

struct ToolSharingSettings: View {
    @AppStorage(DemoLanguage.preferenceKey) private var language = DemoLanguage.initialCode
    @Environment(\.scenePhase) private var phase
    @State private var store = Store<ToolSharing>(initialState: .init(), run: ToolRegistration.run)

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    control
                } label: {
                    Label("Local inference", systemImage: "macbook")
                        .font(.headline)
                    status
                }
                if store.state.failed || store.state.status == .unavailable {
                    Text("Integration is unavailable. Check the installation and try again.")
                        .foregroundStyle(.secondary)
                    Button("Check Again") { store.send(.request(.inspect)) }
                }
                Text("Allow apps signed by the same development team to use verified models on this Mac.")
                Text("Requests stay on this Mac. The background service can run after you quit Core AI Tools.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("App Integration")
            }
            Section {
                LabeledContent("Rewrite drafts", value: "Qwen3.8 27B")
                LabeledContent("Classify requests", value: "JEV-27B")
                LabeledContent("Embed text", value: "EmbeddingGemma 2")
            } footer: {
                Text(
                    "Prepare models in the Models view. Only one service model stays loaded, for about 90 seconds after use."
                )
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 454)
        .environment(\.locale, Locale(identifier: language))
        .onAppear { store.send(.request(.inspect)) }
        .onChange(of: phase) { _, value in
            if value == .active { store.send(.request(.inspect)) }
        }
    }

    @ViewBuilder private var status: some View {
        switch store.state.status {
        case .off: Text("Integration is off")
        case .on: Text("Integration is on")
        case .approval: Text("Requires approval in System Settings")
        case .unsigned: Text("Use a team-signed app to enable integration.")
        case .unavailable: EmptyView()
        case nil: Text("Preparing the service…")
        }
    }

    @ViewBuilder private var control: some View {
        if store.state.pending != nil {
            ProgressView().controlSize(.small)
        } else if store.state.status == .off {
            Button("Enable Integration") { store.send(.request(.enable)) }
        } else if store.state.status == .on || store.state.status == .approval {
            VStack(alignment: .trailing) {
                if store.state.status == .approval {
                    Button("Review Login Items") { store.send(.request(.settings)) }
                }
                Button("Disable Integration") { store.send(.request(.disable)) }
            }
        }
    }
}

@MainActor
private enum ToolRegistration {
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
            case .notRegistered: .off
            default: .unavailable
            }
        send(.finished(action, status, failed))
    }
}
