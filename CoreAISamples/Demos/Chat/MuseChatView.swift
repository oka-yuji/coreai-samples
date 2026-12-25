import ConversationFeature
import CoreAIBackend
import FeatureStore
import ModelLibraryFeature
import SwiftUI

struct MuseChatView: View {
    let store: Store<MuseChatFeature>
    let directory: URL?
    @State private var effort = MuseEffort.low
    @FocusState private var editing: Bool

    var body: some View {
        let state = store.state
        VStack(spacing: 0) {
            if let directory {
                HStack {
                    Label("Local text chat", systemImage: "text.bubble")
                        .font(.headline)
                    Spacer()
                    Button("New Chat", systemImage: "square.and.pencil") {
                        store.send(.reset)
                    }
                    .disabled(state.phase != .idle || (state.exchanges.isEmpty && state.draft.isEmpty))
                }
                .padding()
                Divider()
                if state.exchanges.isEmpty && state.phase == .idle {
                    ContentUnavailableView {
                        Label("Chat with Muse Glimmer", systemImage: MuseDemoCatalog.symbol)
                    } description: {
                        Text(
                            "Messages stay in this window. The first reply includes model verification and preparation."
                        )
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 22) {
                                ForEach(state.exchanges.indices, id: \.self) { index in
                                    let exchange = state.exchanges[index]
                                    MuseMessage(text: exchange.question, fromUser: true)
                                    MuseMessage(text: exchange.answer, fromUser: false)
                                }
                                if state.phase == .responding {
                                    MuseMessage(text: state.draft, fromUser: true)
                                    HStack(spacing: 10) {
                                        ProgressView().controlSize(.small)
                                        Text(
                                            state.isLoaded
                                                ? "Generating a reply…" : "Preparing Muse and generating a reply…"
                                        )
                                        .foregroundStyle(.secondary)
                                    }
                                } else if state.phase == .stopping {
                                    ProgressView("Releasing Muse…").controlSize(.small)
                                }
                                Color.clear.frame(height: 1).id("end")
                            }
                            .frame(maxWidth: 780, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        .onChange(of: state.phase, initial: true) { _, _ in
                            proxy.scrollTo("end", anchor: .bottom)
                        }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    if let failure = state.failure {
                        Label {
                            switch failure {
                            case .invalidInput:
                                Text("Check your message for reserved tokens or start a new chat.")
                            case .contextLimit:
                                Text("The chat is too long. Shorten your message or start a new chat.")
                            case .unfinished:
                                Text("Muse reached the reply limit. Try a shorter request or less reasoning.")
                            case .unavailable:
                                Text("Muse could not open the model. Check the imported folder in Models.")
                            case .inference:
                                Text("Muse could not finish the reply. Your message is ready to try again.")
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .foregroundStyle(.secondary)
                    }
                    TextField(
                        "Message Muse Glimmer",
                        text: Binding(get: { store.state.draft }, set: { store.send(.edit($0)) }), axis: .vertical
                    )
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .lineLimit(2...8)
                    .focused($editing)
                    .disabled(state.phase != .idle)
                    HStack {
                        Picker("Reasoning effort", selection: $effort) {
                            Text("Low").tag(MuseEffort.low)
                            Text("Medium").tag(MuseEffort.medium)
                            Text("High").tag(MuseEffort.high)
                            Text("Extra high").tag(MuseEffort.xhigh)
                        }
                        .fixedSize()
                        .disabled(state.phase != .idle)
                        Spacer()
                        if state.phase == .idle {
                            Button("Send", systemImage: "arrow.up.circle.fill") {
                                store.send(.send(directory, effort: effort.rawValue))
                            }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(!state.canSend)
                        } else {
                            Button("Stop", systemImage: "stop.fill") { store.send(.end) }
                                .keyboardShortcut(.cancelAction)
                                .disabled(state.phase == .stopping)
                        }
                    }
                }
                .padding()
                .onChange(of: state.phase, initial: true) { _, phase in
                    editing = phase == .idle
                }
            } else {
                ContentUnavailableView {
                    Label("Import Muse Glimmer", systemImage: "folder.badge.plus")
                } description: {
                    Text(
                        "Use Import next to Muse Glimmer in Models. Choose the INT8 folder containing SHA256SUMS, the model and the tokenizer."
                    )
                }
            }
        }
        .navigationTitle(Text(verbatim: MuseDemoCatalog.title))
    }
}
