import FeatureStore
import ModelLibraryFeature
import ModelLibraryUI
import SpeechFeature
import SwiftUI

struct ConversationSidebar: View {
    let voiceDesign: Store<SpeechFeature>
    @Environment(DemoNavigator.self) private var navigator
    @Environment(MacModelLibrary.self) private var library
    @State private var deletion: ModelDeletionRequest?

    var body: some View {
        VStack(spacing: 0) {
            storage
            list
        }
        .demoNavigationTitle("Models")
        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        .onAppear { library.refresh() }
        .onChange(of: settledArtifacts) { library.measureStorage() }
    }

    @ViewBuilder private var list: some View {
        let list = List(selection: selection) {
            ForEach(DemoModel.allCases, id: \.self) { model in
                Section {
                    if let failure = failure(of: model) { LibraryFailureView(failure: failure) }
                    ForEach(model.demos) { demoRow($0) }
                } header: {
                    header(model)
                }
            }
        }
        if let store = library.store {
            list.modelDeletionAlert(store: store, deletion: $deletion)
        } else {
            list
        }
    }

    private var selection: Binding<Demo?> {
        Binding {
            navigator.selection
        } set: {
            if let demo = $0 { navigator.selection = demo }
        }
    }

    private var settledArtifacts: [String] {
        library.store?.state.installations.filter { !$0.value.phase.isBusy }.keys.sorted() ?? []
    }

    private var storage: some View {
        let downloaded = library.downloadedSize.formatted(.byteCount(style: .file))
        let available = library.availableSpace.formatted(.byteCount(style: .file))
        return Text("Downloaded \(downloaded) · Available \(available)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
    }

    private func header(_ model: DemoModel) -> some View {
        HStack(spacing: 0) {
            Text(verbatim: model.title)
            Spacer(minLength: 4)
            if let store = library.store, let entry = store.state.catalog.model(model.libraryID) {
                let inUse = blocksChange(model)
                ModelInformationButton(store: store, model: entry, inUse: inUse, change: variantChange(model))
                if store.state.selectedArtifact(for: entry.id)?.sourceKind != nil {
                    ModelAcquisitionControls(
                        store: store, model: entry,
                        requestDeletion: { deletion = ModelDeletionRequest(model: entry, artifact: $0) },
                        deletionDisabled: inUse)
                }
            }
        }
        .controlSize(.small)
    }

    private func blocksChange(_ model: DemoModel) -> Bool {
        library.isInUse(model) || (model == .voxcpm2 && voiceDesign.state.phase == .stopping)
    }

    private func variantChange(_ model: DemoModel) -> VariantChange? {
        guard model == .voxcpm2, blocksChange(model) else { return nil }
        if navigator.selection == .voiceDesign {
            return .closeDemo { [navigator] in navigator.selection = nil }
        }
        let ownUsage = library.store?.state.usages[model.libraryID]?.isActive == true
        return voiceDesign.state.phase == .stopping || ownUsage ? .finishing : .otherWindow
    }

    private func failure(of model: DemoModel) -> ModelLibraryFailure? {
        guard let state = library.store?.state, let artifact = state.selectedArtifact(for: model.libraryID) else {
            return nil
        }
        return state.installations[artifact.id]?.failure
    }

    private func demoRow(_ demo: Demo) -> some View {
        Label(LocalizedStringKey(demo.summary), systemImage: demo.systemImage).lineLimit(nil).tag(demo)
    }
}

private enum VariantChange {
    case closeDemo(@MainActor () -> Void)
    case finishing
    case otherWindow
}

private struct ModelInformationButton: View {
    let store: Store<ModelLibraryFeature>
    let model: LibraryModel
    let inUse: Bool
    var change: VariantChange?
    @State private var showing = false
    @State private var message: Text?
    @Environment(\.locale) private var locale

    var body: some View {
        Button {
            message = nil
            showing = true
        } label: {
            Image(systemName: "info.circle")
                .frame(
                    minWidth: ModelAcquisitionControls.minimumControlSize,
                    minHeight: ModelAcquisitionControls.minimumControlSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model information")
        .accessibilityValue(Text(verbatim: model.name))
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 12) {
                ModelInformationView(store: store, model: model, inUse: inUse)
                switch change {
                case .closeDemo(let close)?:
                    Button("Close Demo and Change Variant") { close() }
                        .accessibilityIdentifier("models.closeDemo")
                case .finishing?:
                    Text("Finishing the previous demo…").font(.callout).foregroundStyle(.secondary)
                case .otherWindow?:
                    Text("\(model.name) is in use in another window. Close its demo there to change the variant.")
                        .font(.callout).foregroundStyle(.secondary)
                case nil:
                    EmptyView()
                }
                if let artifact = store.state.selectedArtifact(for: model.id),
                    let resource = store.state.installations[artifact.id]?.resource
                {
                    Button("Clear Prepared Copy") {
                        do {
                            try MacModelLibrary.clearPrepared(resource.directory, artifact: artifact)
                            message = Text(
                                "Removed the prepared copy of \(model.name). The next load prepares it again.")
                        } catch {
                            let detail =
                                ChatViewModel.preparedCopyMessage(for: error).map {
                                    DemoStrings(locale: locale).text($0)
                                } ?? error.localizedDescription
                            message = Text("Could not remove the prepared copy of \(model.name): \(detail)")
                        }
                    }
                    .help("Remove the copy this app prepared for the GPU. The next load prepares it again.")
                    .disabled(store.state.session?.selection.modelID == model.id || inUse)
                    if let message { message.font(.callout).foregroundStyle(.secondary) }
                }
            }
            .padding()
            .frame(width: 360)
            .environment(\.locale, locale)
        }
    }
}
