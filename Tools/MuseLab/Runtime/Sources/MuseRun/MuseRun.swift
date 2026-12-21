import Foundation

@main
struct MuseRun {
    @MainActor
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 2 || args.count == 6 else { throw RunError.invalidRequest }
            let probe = args.count == 6 ? try Probe(args) : nil
            let session = try await Session(asset: URL(fileURLWithPath: args[1]))
            if let probe {
                try await session.probe(probe)
                return
            }
            while let line = readLine() {
                do {
                    let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                    let output = try await Task { @MainActor in try await session.generate(request) }.value
                    try output.send()
                } catch is CancellationError {
                    try Event(kind: "cancelled").send()
                } catch {
                    try Event(kind: "error", reason: String(describing: error)).send()
                }
            }
        } catch {
            FileHandle.standardError.write(Data("Failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
