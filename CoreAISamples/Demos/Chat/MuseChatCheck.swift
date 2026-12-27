import ConversationFeature
import FeatureStore
import Foundation
import ModelLibraryFeature
import ModelLibraryStorage
import Observation

@MainActor
enum MuseChatCheck {
    static func run(file: URL) async -> Int32 {
        do {
            let inputs = try JSONDecoder().decode([String].self, from: Data(contentsOf: file))
            guard inputs.count == 2, inputs.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                let entry = try MacDemoCatalog.make(library: MacModelLibraryServices.root).model(
                    MuseDemoCatalog.selection.modelID),
                let artifact = entry.artifacts.first,
                case .ready(let resource) = try await MacModelLibraryServices.storage.inspect(
                    model: entry, artifact: artifact)
            else { return 1 }
            let runner = MuseChatRunner(currentDate: { "2026-12-22" })
            let store = Store<MuseChatFeature>(initialState: MuseChatState(), run: runner.run)
            let directory = resource.directory
            var success = true
            for prompt in inputs {
                store.send(.edit(prompt))
                store.send(.send(directory, effort: "low"))
                await settle(store)
                guard store.state.failure == nil, let turn = store.state.exchanges.last,
                    turn.question == prompt, !turn.answer.isEmpty,
                    await MacModelLibraryServices.storage.activeLeases(identity: resource.identity) == 1
                else {
                    print("Muse check failed: \(String(describing: store.state.failure))")
                    success = false
                    break
                }
                print("Turn \(store.state.exchanges.count) (\(turn.outputCount) tokens): \(turn.answer)")
            }
            let previous = store.state.exchanges.first
            store.send(.reset)
            await settle(store)
            guard success, let previous, store.state.exchanges.isEmpty,
                await MacModelLibraryServices.storage.activeLeases(identity: resource.identity) == 0
            else { return 1 }
            store.send(.edit(previous.question))
            store.send(.send(directory, effort: "low"))
            await settle(store)
            let matches = store.state.exchanges == [previous]
            store.send(.end)
            await settle(store)
            let count = await MacModelLibraryServices.storage.activeLeases(identity: resource.identity)
            print("Muse replay matched: \(matches), remaining leases: \(count)")
            return matches && count == 0 ? 0 : 1
        } catch {
            print("Could not verify the installed Muse model.")
            return 1
        }
    }

    private static func settle(_ store: Store<MuseChatFeature>) async {
        for await phase in Observations({ store.state.phase }) {
            if phase == .idle { return }
        }
    }
}
