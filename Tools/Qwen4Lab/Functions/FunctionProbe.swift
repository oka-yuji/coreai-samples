import CoreAI
import Foundation

@main
struct FunctionProbe {
    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("Probe failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func run(_ args: [String]) async throws {
        guard args.count == 5 else { throw Problem.invalid("model rows fixture output entry") }
        let root = URL(fileURLWithPath: args[0], isDirectory: true)
        let entries = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let meta = try Manifest.decoder.decode(
            Manifest.self, from: Data(contentsOf: root.appending(path: "metadata.json")))
        guard let asset = meta.assets["main"], asset.hasSuffix(".aimodel"), !asset.contains("/"),
            meta.metadataVersion == "tr-qwen4-1", meta.language.vocabSize == 248320,
            entries.count == 1, let tokens = entries.first?.tokens, tokens.count == 197,
            tokens.allSatisfy({ (0..<248320).contains($0) })
        else { throw Problem.invalid("Fixture or graph metadata") }
        guard ["main", "mainroutes", "decode"].contains(args[4]) else {
            throw Problem.invalid("Unknown or incompatible entry")
        }
        var options = SpecializationOptions.default
        options.expectFrequentReshapes = true
        let model = try await AIModel.specialize(contentsOf: root.appending(path: asset), options: options)
        let main = try GraphEntry(model, "main")
        let decode = args[4] == "main" ? main : try GraphEntry(model, args[4], matching: main.descriptor)
        guard case .ndArray(let spec) = main.descriptor.inputDescriptor(of: "ple_rows") else {
            throw Problem.invalid("Missing external table input")
        }
        let rows = try RowTable(folder: URL(fileURLWithPath: args[1]), spec: spec, hash: meta.language.ngramHash)
        let destination = URL(fileURLWithPath: args[3], isDirectory: true)
        try FileManager.default.createDirectory(
            at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for length in [1, 16, 128, 129, 197] {
            var state = try ProbeState(main.descriptor)
            var history: [Int32] = []
            for index in 0...5 {
                try Task.checkCancellation()
                let entry = index == 0 ? main : decode
                let next = tokens[history.count % tokens.count]
                let chunk = index == 0 ? tokens.prefix(length) : [next][...]
                let positions = Array(0..<Int32(history.count + chunk.count))
                let begin = ContinuousClock.now
                let inputs = [
                    "input_ids": try entry.vector("input_ids", chunk),
                    "position_ids": try entry.vector("position_ids", positions[...]),
                    "ple_rows": try rows.read(ids: chunk, previous: history),
                ]
                let output = try await state.evaluate(entry, inputs)
                let milliseconds = (ContinuousClock.now - begin) / .milliseconds(1)
                history.append(contentsOf: chunk)
                guard output.strides.last == 1, output.interleaveLayout == nil else {
                    throw Problem.invalid("Unsupported output stride")
                }
                let bytes = output.view(as: Float16.self).withUnsafePointer { pointer, _, _ in
                    Data(bytes: pointer, count: 248320 * MemoryLayout<Float16>.stride)
                }
                try bytes.write(
                    to: destination.appending(path: "out-\(length)-\(index).f16"), options: .withoutOverwriting)
                print(length, index, milliseconds)
            }
        }
    }
}
