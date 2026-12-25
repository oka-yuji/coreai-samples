import CoreAI
import Foundation

struct MuseGraph: MuseModel {
    private let model: AIModel
    private let main: MuseEntry
    private let prefill: MuseEntry

    init(bundle: URL) async throws {
        var options = SpecializationOptions(preferredComputeUnitKind: .gpu)
        options.expectFrequentReshapes = true
        let model = try await AIModel.specialize(
            contentsOf: bundle.appending(path: "evoLongFull.aimodel"), options: options)
        try Task.checkCancellation()
        self.model = model
        main = try MuseEntry(model, "main")
        prefill = try MuseEntry(model, "prefill")
        try main.validatePair(prefill)
    }

    func makeState(capacity: Int) throws -> any MuseDecoding {
        try MuseMemory(main: main, prefill: prefill, capacity: capacity)
    }
}
