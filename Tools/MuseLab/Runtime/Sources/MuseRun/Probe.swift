import Foundation

struct Probe {
    let ids: [Int32]
    let lengths: [Int]
    let folder: String
    let chunk: Int
    let mode: String

    init(_ args: [String]) throws {
        guard args.count == 6, let size = Int(args[4]), (1...2048).contains(size),
            ["step", "split", "restore", "batch"].contains(args[5]),
            args[5] != "step" || size == 1
        else { throw RunError.invalidRequest }
        let url = URL(fileURLWithPath: args[2])
        let test = try JSONDecoder().decode(ProbeInput.self, from: Data(contentsOf: url))
        try Request(ids: test.ids, limit: 1, chunk: size).validate()
        guard test.lengths.last == test.ids.count, test.lengths == Set(test.lengths).sorted(),
            test.lengths.allSatisfy({ $0 > 0 })
        else { throw RunError.invalidRequest }
        ids = test.ids
        lengths = test.lengths
        folder = args[3]
        chunk = size
        mode = args[5]
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    }
}
