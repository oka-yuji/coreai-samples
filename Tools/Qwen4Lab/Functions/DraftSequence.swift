struct DraftSequence: Decodable {
    let expected: [Int32]
    let first: [Int32]
    let second: [Int32]

    func validate() throws {
        guard expected.count == 14, first.count == 13, second.count == 13,
            expected.allSatisfy({ (0..<248044).contains($0) }),
            (first + second).allSatisfy({ (0..<248320).contains($0) })
        else { throw Problem.invalid("Expected one fixed, non-terminating diagnostic sequence") }
    }
}
