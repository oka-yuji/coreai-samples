import Foundation

struct Request: Decodable, Sendable {
    let ids: [Int32]
    let limit: Int
    var chunk: Int?
    var stream: Bool?
    var cancelAfter: Int?
    var failAfter: Int?

    func validate() throws {
        guard !ids.isEmpty, ids.count < 8192, (1...(8192 - ids.count)).contains(limit),
            (1...2048).contains(chunk ?? 128), ids.allSatisfy(Self.isText),
            cancelAfter == nil || failAfter == nil
        else { throw RunError.invalidRequest }
        if let step = cancelAfter ?? failAfter, !(1...limit).contains(step) {
            throw RunError.invalidRequest
        }
    }

    func prefill(at start: Int) -> Range<Int>? {
        let remaining = ids.count - start - 1
        guard remaining > 0 else { return nil }
        let count = min(remaining, chunk ?? 128, 2048 - start % 2048)
        return start..<(start + count)
    }

    static func isText(_ id: Int32) -> Bool {
        (0..<202048).contains(id) && id != 200091 && id != 200092
    }

    static func isStop(_ id: Int32) -> Bool {
        id == 200001 || id == 200008
    }
}
