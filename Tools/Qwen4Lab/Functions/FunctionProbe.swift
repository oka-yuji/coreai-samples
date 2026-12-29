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
        let prime = args.count == 6 && args.last == "--prime"
        let idle = args.count == 6 && args.last == "--idle"
        let windows = args.count == 7 && args[5] == "--windows" && args[4] == "main"
        guard args.count == 5 || prime || (idle && args[4] == "decode") || windows else {
            throw Problem.invalid("model rows fixture output entry [--prime|--idle|--windows proposals]")
        }
        let root = URL(fileURLWithPath: args[0], isDirectory: true)
        let entries = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        let data = try Data(contentsOf: root.appending(path: "metadata.json"))
        try GraphFormat.validate(data)
        let meta = try Manifest.decoder.decode(Manifest.self, from: data)
        guard let asset = meta.assets["main"], asset.hasSuffix(".aimodel"), !asset.contains("/"),
            meta.metadataVersion == "tr-qwen4-1", meta.language.vocabSize == 248320,
            entries.count == 1, let tokens = entries.first?.tokens, tokens.count == 197,
            tokens.allSatisfy({ (0..<248320).contains($0) })
        else { throw Problem.invalid("Fixture or graph metadata") }
        let destination = URL(fileURLWithPath: args[3], isDirectory: true)
        try FileManager.default.createDirectory(
            at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let memory =
            ProcessInfo.processInfo.environment["QWEN4_RESIDENCY"] == "1" ? Residency(directory: destination) : nil
        let graph = try await SharedGraph(asset: root.appending(path: asset), entry: args[4], memory: memory)
        let main = graph.prompt
        guard case .ndArray(let spec) = main.descriptor.inputDescriptor(of: "ple_rows") else {
            throw Problem.invalid("Missing external table input")
        }
        let rows = try RowTable(folder: URL(fileURLWithPath: args[1]), spec: spec, hash: meta.language.ngramHash)
        if windows {
            let file = URL(fileURLWithPath: args[6])
            let proposals = try JSONDecoder().decode(DraftSequence.self, from: Data(contentsOf: file))
            try await WindowStudy(graph: graph, rows: rows).measure(tokens, proposals)
            return
        }
        if idle {
            try await IdleStudy(graph: graph, rows: rows, memory: memory).measure(tokens)
            return
        }
        if prime {
            let start = ContinuousClock.now
            try await prepare(graph.decode, rows: rows, token: tokens[0])
            let duration = (ContinuousClock.now - start) / .milliseconds(1)
            try Data(String(duration).utf8).write(
                to: destination.appending(path: "priming-ms.txt"), options: .withoutOverwriting)
        }
        for length in [1, 16, 128, 129, 197] {
            var state = try ProbeState(main.descriptor)
            var history: [Int32] = []
            for index in 0...5 {
                try Task.checkCancellation()
                let entry = index == 0 ? main : graph.decode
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
                if length == 197 && index == 5, let memory {
                    try withExtendedLifetime((graph, rows, state)) {
                        try memory.capture("active")
                    }
                }
            }
        }
    }

    private static func prepare(_ entry: GraphEntry, rows: RowTable, token: Int32) async throws {
        try Task.checkCancellation()
        var scratch = try ProbeState(entry.descriptor)
        let input = [token][...]
        let inputs = [
            "input_ids": try entry.vector("input_ids", input),
            "position_ids": try entry.vector("position_ids", [0][...]),
            "ple_rows": try rows.read(ids: input, previous: []),
        ]
        _ = try await scratch.evaluate(entry, inputs)
    }
}
