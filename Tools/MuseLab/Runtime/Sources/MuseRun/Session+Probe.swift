import CoreAI
import Foundation

extension Session {
    func probe(_ args: [String]) async throws {
        guard args.count == 6, let chunk = Int(args[4]), chunk > 0 else { throw RunError.mismatch("args") }
        let test = try JSONDecoder().decode(Probe.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        try Request(ids: test.ids, limit: 1, chunk: chunk).validate()
        guard test.lengths.last == test.ids.count, test.lengths == Set(test.lengths).sorted(),
            test.lengths.allSatisfy({ $0 > 0 }), ["step", "split", "restore", "batch"].contains(args[5]),
            args[5] != "step" || chunk == 1
        else { throw RunError.invalidRequest }
        let folder = args[3]
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        let mode = args[5]
        var cache = try Memory(main.d)
        var t = 0
        for target in test.lengths {
            if mode == "batch" {
                cache = try Memory(main.d)
                t = 0
            }
            while t < target {
                let n = min(target - t, chunk, 2048 - t % 2048)
                let one = mode == "step" || mode == "batch" && target <= 2048
                let read = one ? n : min(n, max(1, target - t - 1))
                let end = t + read
                let entry = one || end == target ? main : fill
                let result = try await cache.step(entry, test.ids[t..<end], end)
                if end == target {
                    guard let y = result, y.interleaveLayout == nil, y.strides.last == 1 else {
                        throw RunError.mismatch("logits")
                    }
                    let name = folder + "/" + String(target)
                    let data = y.rawView().withUnsafeBytes { ptr, _, _ in
                        Data(bytes: ptr.advanced(by: (y.shape[1] - 1) * y.strides[1] * 2), count: 202048 * 2)
                    }
                    try data.write(to: URL(fileURLWithPath: name + ".logits"), options: .withoutOverwriting)
                    try cache.dump(name)
                    try Event(kind: "probe", inputCount: target).send()
                    if mode == "restore", target < test.ids.count {
                        let point = try cache.snapshot(main.d)
                        _ = try await cache.step(main, [Int32(1010)][...], target + 1)
                        cache = point
                    }
                }
                t = end
            }
        }
    }
}
