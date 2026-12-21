struct Prediction {
    private(set) var tokens: [Int32] = []
    private(set) var stop: Int32?

    mutating func append(_ id: Int32) throws -> Bool {
        guard stop == nil, Request.isText(id) else { throw RunError.invalidRequest }
        if Request.isStop(id) {
            stop = id
            return false
        }
        tokens.append(id)
        return true
    }
}
