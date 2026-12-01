import CoreAI

struct ProvisionalRead {
    let start: Int
    let previousLogits: [Float16]?
    let previousOutputs: OutputRows
    var logits: [[Float16]] = []
    var outputs: [String: (make: (Int) -> NDArray, rows: [[Float16]])]
}
