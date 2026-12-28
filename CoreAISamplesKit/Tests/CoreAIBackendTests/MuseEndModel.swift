import Synchronization

@testable import CoreAIBackend

final class MuseEndModel: MuseModel {
    let calls = Mutex(0)

    func makeState(capacity: Int) throws -> any MuseDecoding {
        let first = calls.withLock {
            $0 += 1
            return $0 == 1
        }
        return MuseInferenceModelFake(output: first ? Array(repeating: 33, count: 1024) : [42, 200008])
    }
}
