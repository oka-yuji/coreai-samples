enum ProvisionalReadError: Error, Equatable {
    case inProgress
    case needsReset
    case notInProgress
    case noTokens
    case fixedState
    case countOutOfRange(count: Int, read: Int)
    case rowOutOfRange(row: Int, rows: Int)
    case notRead(String)
}
