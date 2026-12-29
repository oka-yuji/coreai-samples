import CoreAI
import Foundation

struct SharedGraph {
    let model: AIModel
    let prompt: GraphEntry
    let decode: GraphEntry

    init(asset: URL, entry: String, memory: Residency?) async throws {
        try memory?.capture("before")
        var options = SpecializationOptions.default
        options.expectFrequentReshapes = true
        let model = try await AIModel.specialize(contentsOf: asset, options: options)
        try memory?.capture("specialized")
        let main = try GraphEntry(model, "main")
        try memory?.capture("main")
        decode = entry == "main" ? main : try GraphEntry(model, entry, matching: main.descriptor)
        try memory?.capture("bound")
        self.model = model
        prompt = main
    }
}
