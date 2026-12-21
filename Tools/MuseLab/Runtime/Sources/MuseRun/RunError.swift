enum RunError: Error {
    case mismatch(String)
    case invalidRequest
    case nonfinite
    case injected
}
