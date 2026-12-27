import Synchronization

@testable import CoreAIBackend

final class MuseBudgetModel: MuseModel {
    let capacities = Mutex<[Int]>([])

    func makeState(capacity: Int) throws -> any MuseDecoding {
        let second = capacities.withLock { history in
            history.append(capacity)
            return history.count == 2
        }
        if second { throw MuseInferenceError.insufficientMemory }
        return MuseInferenceModelFake(capacity: capacity)
    }
}
