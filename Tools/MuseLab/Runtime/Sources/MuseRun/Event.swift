import Foundation

struct Event: Encodable, Sendable {
    let kind: String
    var token: Int32?
    var tokens: [Int32]?
    var reason: String?
    var inputCount: Int?
    var milliseconds: [Double]?
    var values: [String: Double]?

    func send() throws {
        var data = try JSONEncoder().encode(self)
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    }
}
