import Foundation

struct MusePrefix: Sendable {
    let id: UUID
    let input: [Int32]
    let position: Int
    let capacity: Int
    let date: String
    let effort: MuseEffort
    let state: any MuseDecoding

    func accepts(
        _ link: MuseContinuation, input ids: [Int32], capacity: Int, date: String, effort: MuseEffort
    ) -> Bool {
        guard id == link.previous, id != link.retain, self.capacity == capacity,
            self.date == date, self.effort == effort, ids.count > input.count,
            MuseContextWindow.prefillCount(at: 0, until: ids.count - 1)
                == MuseContextWindow.prefillCount(at: 0, until: input.count - 1)
        else { return false }
        return ids.starts(with: input)
    }
}
